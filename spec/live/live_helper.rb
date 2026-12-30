# frozen_string_literal: true

# Every live spec requires this file first. It stops the whole run, with a
# failing exit status, when a program the live specs need isn't installed or
# can't run: skipping instead would look like a pass. CONTRIBUTING.md
# "Developing" lists the same packages.

abort "The live specs can't run as root: dovecot refuses to." if Process.uid.zero?

# Program => the Fedora package it comes in.
needed = { 'thunderbird' => 'thunderbird', 'dovecot' => 'dovecot', 'setsid' => 'util-linux' }

missing = needed.reject do |program, _|
  ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |dir|
    path = File.join(dir, program)
    File.file?(path) && File.executable?(path)
  end
end

unless missing.empty?
  abort "The live specs need #{missing.keys.join(', ')}, not found on PATH. On Fedora:\n  " \
        "sudo dnf install #{missing.values.join(' ')}\nSee CONTRIBUTING.md, \"Developing\"."
end
