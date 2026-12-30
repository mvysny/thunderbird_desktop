# frozen_string_literal: true

require 'json'
require 'socket'

# Runs JavaScript inside a Thunderbird started with +MOZ_MARIONETTE=1+, with
# Thunderbird's own privileges, to see what a launch opened:
#
#   Marionette.run(port, 'resolve(Services.wm.getMostRecentWindow(null).document.title);')
#   # => "Write: Hi - Thunderbird"
#
# For specs only (AGENTS.md § "Invariants").
#
# == Implementation details
#
# Mozilla's remote protocol is JSON behind its length, over TCP: a command is
# +[0, id, name, params]+, its reply +[1, id, error, result]+. Chrome context,
# Mozilla's word for the program's own JavaScript, needs
# +MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1+ in Thunderbird's environment as well.
class Marionette
  # Thunderbird answered a command with an error.
  class Error < StandardError; end

  # @param port [Integer]
  # @param script [String] a function's body, which ends by calling
  #   +resolve(value)+; a top-level +await+ is a syntax error in it.
  # @return [Object] that value, by way of JSON.
  # @raise [Error]
  # @raise [SystemCallError] when nothing listens there, or Thunderbird still
  #   starts and resets the connection.
  def self.run(port, script)
    marionette = new(port)
    marionette.command('WebDriver:NewSession')
    marionette.command('Marionette:SetContext', value: 'chrome')
    marionette.command('WebDriver:ExecuteAsyncScript', args: [], scriptTimeout: 10_000,
                                                       script: "const [resolve] = arguments;\n#{script}")['value']
  ensure
    marionette&.close
  end

  # @param port [Integer]
  def initialize(port)
    @socket = TCPSocket.new('127.0.0.1', port)
    @id = 0
    read # its greeting
  end

  # @param name [String]
  # @param params [Hash{Symbol => Object}]
  # @return [Hash{String => Object}, nil] the command's result.
  # @raise [Error]
  def command(name, **params)
    packet = JSON.generate([0, @id += 1, name, params])
    @socket.write("#{packet.bytesize}:#{packet}")
    loop do
      type, id, error, result = read
      next unless type == 1 && id == @id
      raise Error, "#{name}: #{error['message']}" if error

      return result
    end
  end

  # Disconnects, which ends the session.
  #
  # @return [void]
  def close = @socket.close

  private

  # @return [Object] the next packet.
  def read
    length = @socket.gets(':') or raise Error, 'Thunderbird closed the connection'
    JSON.parse(@socket.read(Integer(length.chomp(':'))))
  end
end
