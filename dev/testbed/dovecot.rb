# frozen_string_literal: true

require 'etc'
require 'fileutils'
require 'socket'
require 'time'
require 'tmpdir'

class Testbed
  # An IMAP server on a free loopback port, run by whoever calls:
  #
  #   dovecot = Dovecot.start(accounts: [account])
  #   dovecot.port   # => 41873
  #   dovecot.stop
  #
  # == Implementation details
  #
  # It serves Maildir, a file per message, whose mtime is the message's IMAP
  # +INTERNALDATE+. Dovecot's mbox driver adds headers of its own to the file.
  #
  # Everything it writes is in one folder under the temporary one: a socket's
  # path can't exceed 108 bytes. The configuration is Dovecot 2.4's.
  class Dovecot
    # @return [String] every account's.
    PASSWORD = 'testbed'

    # @param accounts [Array<Account>]
    # @return [Dovecot] a running server.
    # @raise [RuntimeError] as root, which dovecot refuses, or when it doesn't come up.
    def self.start(accounts:) = new(accounts).tap(&:start)

    # @return [Integer]
    attr_reader :port

    # @param accounts [Array<Account>]
    def initialize(accounts)
      @accounts = accounts
    end

    # @return [void]
    def start
      raise "dovecot doesn't serve mail as root; run this as a normal user" if Process.uid.zero?

      @port = TCPServer.open('127.0.0.1', 0) { _1.addr[1] }
      @dir = Dir.mktmpdir('testbed-')
      @accounts.each { write_maildir(_1) }
      File.write("#{@dir}/dovecot.conf", config)
      @pid = Process.spawn('dovecot', '-F', '-c', "#{@dir}/dovecot.conf", in: File::NULL, out: log, err: %i[child out])
      wait_until_listening
      started = true
    ensure # not a rescue, which a SIGTERM's SignalException would pass
      stop unless started
    end

    # Its mail goes with it.
    #
    # @return [void]
    def stop
      if @pid
        Process.kill('TERM', @pid)
        Process.wait(@pid)
        @pid = nil
      end
      FileUtils.rm_rf(@dir) if @dir
    end

    private

    # @return [String]
    def log = "#{@dir}/dovecot.log"

    # Maildir++: INBOX is +<login>/cur/+, +[Gmail]/All Mail+ is
    # +<login>/.[Gmail].All Mail/cur/+.
    #
    # @param account [Account]
    # @return [void]
    def write_maildir(account)
      account.folders.each do |folder, messages|
        dir = File.join(@dir, 'mail', account.address, folder == 'INBOX' ? '' : ".#{folder.tr('/', '.')}")
        %w[cur new tmp].each { FileUtils.mkdir_p(File.join(dir, _1)) }
        messages.each_with_index do |message, i|
          # Dovecot gives out the UIDs in the names' order.
          file = File.join(dir, 'cur', format('%04d.testbed:2,', i + 1))
          File.binwrite(file, message.b.gsub(/\r?\n/n, "\r\n"))
          date = Time.rfc2822(message.b[/^Date:[ \t]*(.+?)\r?$/ni, 1])
          File.utime(date, date, file)
        end
      end
    end

    # @return [void]
    # @raise [RuntimeError] after 10 s, or when dovecot exits first.
    def wait_until_listening
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      begin
        TCPSocket.new('127.0.0.1', port).close
      rescue Errno::ECONNREFUSED
        @pid = nil if Process.wait(@pid, Process::WNOHANG)
        if @pid.nil? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise "dovecot didn't come up:\n#{File.read(log)}"
        end

        sleep 0.05
        retry
      end
    end

    # Any login gets in with the password, to its own Maildir. Every process of
    # it runs as the caller, and only the plain IMAP port is open. Folders nest
    # with +/+, as Gmail's. Their names are UTF-8 on disk and here, and IMAP's
    # own encoding only on the wire.
    #
    # @return [String]
    def config
      user = Etc.getpwuid(Process.uid).name
      # rubocop:disable Style/FormatStringToken -- %{user} is dovecot's
      <<~CONF
        dovecot_config_version = 2.4.0
        dovecot_storage_version = 2.4.0
        protocols = imap
        listen = 127.0.0.1
        base_dir = #{@dir}/run
        state_dir = #{@dir}/state
        log_path = #{log}
        default_internal_user = #{user}
        default_internal_group = #{Etc.getgrgid(Process.gid).name}
        default_login_user = #{user}
        ssl = no
        auth_allow_cleartext = yes

        passdb static {
          password = #{PASSWORD}
        }
        userdb static {
          fields {
            uid = #{Process.uid}
            gid = #{Process.gid}
            home = #{@dir}/home/%{user}
          }
        }

        mail_driver = maildir
        mail_path = #{@dir}/mail/%{user}
        mailbox_list_utf8 = yes
        namespace inbox {
          inbox = yes
          separator = /
          #{special_use}
        }

        service imap-login {
          chroot =
          inet_listener imap {
            port = #{port}
          }
          inet_listener imaps {
            port = 0
          }
        }
      CONF
      # rubocop:enable Style/FormatStringToken
    end

    # One for all the accounts, as the configuration is.
    #
    # @return [String]
    def special_use
      @accounts.flat_map { _1.special_use.to_a }.uniq.map do |folder, mark|
        "mailbox \"#{folder}\" {\n    special_use = #{mark}\n  }"
      end.join("\n  ")
    end
  end
end
