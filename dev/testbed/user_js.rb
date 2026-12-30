# frozen_string_literal: true

require 'json'

class Testbed
  # The preferences of a testbed's profile, which Thunderbird reads at every
  # start: the account, its search on, and no first-run windows or network.
  module UserJs
    # @return [String] stands in for the servers Thunderbird calls on its own.
    NOWHERE = 'testbed.invalid'

    # From Mozilla's own list for an automated profile,
    # +RecommendedPreferences.sys.mjs+ in Thunderbird's +omni.ja+, and
    # Thunderbird's first-run windows.
    #
    # @return [Hash{String => Object}]
    QUIET = {
      # Remote settings.
      'services.settings.server' => 'data:,#remote-settings-dummy/v1',
      'services.settings.loglevel' => 'off',
      'security.remote_settings.intermediates.enabled' => false,
      # Telemetry and data reporting.
      'toolkit.telemetry.enabled' => false,
      'toolkit.telemetry.server' => "https://#{NOWHERE}/telemetry-dummy/",
      'telemetry.fog.test.localhost_port' => -1,
      'datareporting.policy.dataSubmissionEnabled' => false,
      'datareporting.policy.dataSubmissionPolicyBypassNotification' => true,
      'datareporting.healthreport.uploadEnabled' => false,
      'datareporting.healthreport.service.enabled' => false,
      'datareporting.usage.uploadEnabled' => false,
      'app.normandy.api_url' => '',
      # Updates of the app, add-ons, search engines, the user agent.
      'app.update.disabledForTesting' => true,
      'extensions.update.enabled' => false,
      'extensions.update.notifyUser' => false,
      'extensions.update.url' => "http://#{NOWHERE}/extensions-dummy/updateURL",
      'extensions.update.background.url' => "http://#{NOWHERE}/extensions-dummy/updateBackgroundURL",
      'extensions.systemAddon.update.enabled' => false,
      'extensions.getAddons.cache.enabled' => false,
      'extensions.getAddons.discovery.api_url' => 'data:, ',
      'extensions.blocklist.detailsURL' => "http://#{NOWHERE}/extensions-dummy/blocklistDetailsURL",
      'extensions.blocklist.itemURL' => "http://#{NOWHERE}/extensions-dummy/blocklistItemURL",
      'browser.search.update' => false,
      'general.useragent.updates.enabled' => false,
      # Background network services.
      'network.captive-portal-service.enabled' => false,
      'network.connectivity-service.enabled' => false,
      'network.sntp.pools' => NOWHERE,
      'dom.push.connection.enabled' => false,
      'browser.region.network.url' => '',
      'geo.provider.network.url' => '',
      'browser.safebrowsing.blockedURIs.enabled' => false,
      'browser.safebrowsing.downloads.enabled' => false,
      'browser.safebrowsing.malware.enabled' => false,
      'browser.safebrowsing.phishing.enabled' => false,
      # Thunderbird's own first run: no account wizard or provisioner, no
      # start page, no donation tab, no default-client check.
      'mail.provider.enabled' => false,
      'mail.provider.suppress_dialog_on_startup' => true,
      'mailnews.start_page.enabled' => false,
      'mail.shell.checkDefaultClient' => false,
      'mail.rights.version' => 1,
      'app.donation.eoy.version.viewed' => 999
    }.freeze

    # @param account [Account]
    # @param port [Integer] {Dovecot#port}.
    # @return [String] the +user.js+.
    def self.render(account:, port:)
      prefs = QUIET.merge(account_prefs(account, port),
                          # Fedora ships it off.
                          'mailnews.database.global.indexer.enabled' => true,
                          # Any free one, written to the profile.
                          'marionette.port' => 0)
      prefs.map { |name, value| "user_pref(#{JSON.generate(name)}, #{JSON.generate(value)});\n" }.join
    end

    # The IMAP account, and Local Folders, which every profile has.
    #
    # @param account [Account]
    # @param port [Integer]
    # @return [Hash{String => Object}]
    def self.account_prefs(account, port)
      {
        'mail.accountmanager.accounts' => 'account1,account2',
        'mail.accountmanager.defaultaccount' => 'account1',
        'mail.accountmanager.localfoldersserver' => 'server2',
        'mail.account.account1.identities' => 'id1',
        'mail.account.account1.server' => 'server1',
        'mail.account.account2.server' => 'server2',
        'mail.identity.id1.fullName' => account.name,
        'mail.identity.id1.useremail' => account.address,
        'mail.identity.id1.smtpServer' => 'smtp1',
        'mail.identity.id1.valid' => true,
        'mail.server.server1.type' => 'imap',
        'mail.server.server1.hostname' => '127.0.0.1',
        'mail.server.server1.port' => port,
        'mail.server.server1.userName' => account.address,
        'mail.server.server1.name' => account.address,
        'mail.server.server1.socketType' => 0, # plain, on loopback
        'mail.server.server1.authMethod' => 3, # cleartext password
        'mail.server.server1.using_subscription' => false, # shows every folder
        # Only js/sync.js downloads, so that it knows when that is done.
        'mail.server.server1.login_at_startup' => false,
        'mail.server.server1.check_new_mail' => false,
        'mail.server.server1.autosync_offline_stores' => false,
        'mail.server.server2.type' => 'none',
        'mail.server.server2.hostname' => 'Local Folders',
        'mail.server.server2.userName' => 'nobody',
        'mail.server.server2.name' => 'Local Folders',
        'mail.server.server2.directory-rel' => '[ProfD]Mail/Local Folders',
        'mail.smtpservers' => 'smtp1',
        'mail.smtp.defaultserver' => 'smtp1',
        'mail.smtpserver.smtp1.hostname' => NOWHERE
      }
    end
    private_class_method :account_prefs
  end
end
