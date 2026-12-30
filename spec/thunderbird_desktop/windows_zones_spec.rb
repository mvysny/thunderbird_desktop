# frozen_string_literal: true

require 'tzinfo'

describe ThunderbirdDesktop::WindowsZones do
  # Debian and Ubuntu lack the old ones, such as Asia/Calcutta.
  it 'names only zones that this system has' do
    zones = ThunderbirdDesktop::WindowsZones::OLSON
    unknown = zones.values.uniq.reject do |name|
      TZInfo::Timezone.get(name)
    rescue TZInfo::InvalidTimezoneIdentifier
      false
    end
    assert_empty unknown
    assert_operator zones.size, :>, 100
    assert_equal 'Asia/Kolkata', zones['India Standard Time']
  end
end
