// Downloads the IMAP accounts' mail and has Gloda index it. Arguments: the
// password; how many messages each folder holds, by "<login>/<folder's path>";
// and the one of them to include in the search though Thunderbird leaves it
// out, or null. Resolves with {} or {error}.
const [password, counts, included, resolve] = arguments;
(async () => {
  const { MailServices } = ChromeUtils.importESModule("resource:///modules/MailServices.sys.mjs");
  const { Gloda } = ChromeUtils.importESModule("resource:///modules/gloda/Gloda.sys.mjs");
  const { GlodaIndexer } = ChromeUtils.importESModule("resource:///modules/gloda/GlodaIndexer.sys.mjs");
  const { GlodaMsgIndexer } = ChromeUtils.importESModule("resource:///modules/gloda/IndexMsg.sys.mjs");
  const { setTimeout } = ChromeUtils.importESModule("resource://gre/modules/Timer.sys.mjs");

  const run = (what, start) => new Promise((ok, fail) => start({
    QueryInterface: ChromeUtils.generateQI(["nsIUrlListener"]),
    OnStartRunningUrl() {},
    OnStopRunningUrl(url, status) {
      Components.isSuccessCode(status) ? ok() : fail(new Error(`${what}: error ${status}`));
    },
  }));
  // Repeats step until missing() is empty; missing() says what isn't there yet.
  const until = async (missing, pause, step) => {
    const deadline = Date.now() + 30000;
    for (;;) {
      await step();
      const what = missing();
      if (!what) return;
      if (Date.now() > deadline) throw new Error(what);
      await new Promise((ok) => setTimeout(ok, pause));
    }
  };
  const charsets = Cc["@mozilla.org/charset-converter-manager;1"].getService(Ci.nsICharsetConverterManager);
  const headers = (folder) => [...folder.msgDatabase.enumerateMessages()];

  const indexed = [];
  const found = new Set();
  for (const { incomingServer: server } of MailServices.accounts.accounts) {
    if (server.type != "imap") continue;

    server.password = password;
    await run("folder discovery", (l) => MailServices.imap.discoverAllFolders(server.rootFolder, l, null));
    for (const folder of server.rootFolder.descendants) {
      const path = charsets.mutf7ToUnicode(folder.QueryInterface(Ci.nsIMsgImapMailFolder).onlineName);
      const key = `${server.username}/${path}`;
      if (!(key in counts)) continue;

      found.add(key);
      // As the account wizard does; an account from user.js lacks it on INBOX.
      folder.setFlag(Ci.nsMsgFolderFlags.Offline);
      // The listener can hear an earlier URL end, and a busy folder downloads
      // nothing without an error, so the folder itself is checked.
      await until(
        () => {
          const hdrs = headers(folder);
          const bodies = hdrs.filter((h) => h.flags & Ci.nsMsgMessageFlags.Offline).length;
          return (hdrs.length < counts[key] || bodies < hdrs.length) &&
            `${key}: ${hdrs.length} of ${counts[key]} headers, ${bodies} bodies`;
        },
        200,
        () => run(`download of ${key}`, (l) => folder.downloadAllForOffline(l, null))
      );
      // What the folder's Properties do.
      if (key == included) Gloda.resetFolderIndexingPriority(folder, true);
      // False for Trash and Junk, unless included. Never with force, which indexes even what is
      // marked as junk.
      if (GlodaMsgIndexer.indexFolder(folder, {})) indexed.push(folder);
    }
  }
  const absent = Object.keys(counts).filter((key) => !found.has(key));
  if (absent.length) throw new Error(`the server has no ${absent.join(", ")}`);

  // Gloda sets a message's gloda-id only once its row is committed. It commits
  // on an idle event that has often fired before it is done, and then not for
  // another 10 s, so the event is repeated: design/thunderbird.md.
  const uncommitted = () => indexed.flatMap(headers).filter(
    (h) => h.getUint32Property("gloda-id") < 32 || h.getUint32Property("gloda-dirty")
  ).length;
  await until(
    () => uncommitted() && `${uncommitted()} messages not indexed`,
    50,
    () => GlodaIndexer.indexing || GlodaIndexer.observe(null, "idle", null)
  );
  // Thunderbird writes a changed preference, as the Trash's name, to prefs.js only half a second later.
  Services.prefs.savePrefFile(null);
  return {};
})().then(resolve, (e) => resolve({ error: String(e) }));
