# frozen_string_literal: true

require 'json'
require 'socket'

class Testbed
  # Runs JavaScript inside a Thunderbird, with its own privileges, over
  # Mozilla's remote protocol:
  #
  #   marionette = Marionette.connect(port: 2828)
  #   marionette.execute('const [to, resolve] = arguments; resolve(to.length);', args: ['a@b.example'])  # => 11
  #   marionette.close
  #
  # For tests only: whoever reaches that port controls the user's mail.
  #
  # == Implementation details
  #
  # A packet is JSON after its length, +12:[1,1,null,{}]+. A command is
  # +[0, id, name, params]+, its reply +[1, id, error, result]+.
  class Marionette
    # Thunderbird answered with an error, or not at all.
    class Error < StandardError; end

    # @param port [Integer]
    # @return [Marionette]
    # @raise [Error]
    def self.connect(port:) = new(TCPSocket.new('127.0.0.1', port)).tap(&:open_session)

    # @param socket [TCPSocket]
    def initialize(socket)
      @socket = socket
      @last_id = 0
      read_packet # its greeting
    end

    # @return [void]
    def open_session
      command('WebDriver:NewSession', {})
      command('Marionette:SetContext', { value: 'chrome' })
    end

    # @param script [String] the body of a plain function, so without a
    #   top-level +await+. It ends by calling its last argument with the result.
    # @param args [Array] its other arguments, anything JSON can say.
    # @param timeout [Numeric] seconds.
    # @return [Object] the result.
    # @raise [Error]
    def execute(script, args: [], timeout: 60)
      command('WebDriver:ExecuteAsyncScript', { script:, args:, scriptTimeout: (timeout * 1000).to_i })['value']
    end

    # Thunderbird serves one session at a time, so the next one waits for this.
    #
    # @return [void]
    def close
      command('WebDriver:DeleteSession', {})
    rescue Error, IOError, SystemCallError
      nil # it is quitting
    ensure
      @socket.close
    end

    private

    # @return [Hash] the result.
    # @raise [Error]
    def command(name, params)
      id = (@last_id += 1)
      payload = JSON.generate([0, id, name, params])
      @socket.write("#{payload.bytesize}:#{payload}")
      loop do
        type, reply_id, error, result = read_packet
        next unless type == 1 && reply_id == id
        raise Error, "#{name}: #{error['error']}: #{error['message']}" if error

        return result
      end
    end

    # @return [Object]
    def read_packet
      length = @socket.gets(':') or raise Error, 'Thunderbird closed the connection'
      JSON.parse(@socket.read(Integer(length.chomp(':'))).force_encoding(Encoding::UTF_8))
    end
  end
end
