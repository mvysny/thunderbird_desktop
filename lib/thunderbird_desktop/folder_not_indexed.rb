# frozen_string_literal: true

module ThunderbirdDesktop
  # Thunderbird keeps every folder of the name asked for out of its index, so a
  # search there can find nothing.
  class FolderNotIndexed < Error
    # @return [Array<MailFolder>] the folders of that name.
    attr_reader :folders

    # @param folders [Array<MailFolder>]
    def initialize(folders)
      @folders = folders
      super("Thunderbird keeps #{folders.map { "#{_1.path} (#{_1.account})" }.join(', ')} out of its search index.")
    end
  end
end
