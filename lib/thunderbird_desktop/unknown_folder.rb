# frozen_string_literal: true

module ThunderbirdDesktop
  # No mail folder has the name asked for.
  class UnknownFolder < Error
    # @return [Array<MailFolder>] every folder there is.
    attr_reader :folders

    # @param name [String]
    # @param folders [Array<MailFolder>]
    def initialize(name, folders)
      @folders = folders
      super("no mail folder is named #{name.inspect}.")
    end
  end
end
