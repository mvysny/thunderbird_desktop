// Adds events to the local calendar that Thunderbird makes in a new profile, as
// an import does. Argument: them as iCalendar text. Resolves with {} or {error}.
const [ics, resolve] = arguments;
(async () => {
  const { cal } = ChromeUtils.importESModule("resource:///modules/calendar/calUtils.sys.mjs");
  const { CalIcsParser } = ChromeUtils.importESModule("resource:///modules/CalIcsParser.sys.mjs");
  const { setTimeout } = ChromeUtils.importESModule("resource://gre/modules/Timer.sys.mjs");

  // The main window makes it while it loads.
  const local = () => cal.manager.getCalendars().find((c) => c.type == "storage");
  const deadline = Date.now() + 30000;
  while (!local()) {
    if (Date.now() > deadline) throw new Error("no local calendar");
    await new Promise((ok) => setTimeout(ok, 50));
  }
  const calendar = local();
  // It is off until the user turns it on.
  calendar.setProperty("disabled", false);
  // By itself it saves that to prefs.js, which the gem goes by, only a moment later.
  Services.prefs.savePrefFile(null);

  // Puts an edited occurrence into its series. It only logs what it can't read.
  const parser = new CalIcsParser();
  parser.parseString(ics);
  const events = parser.getItems();
  if (!events.length) throw new Error("no events in the iCalendar text");
  for (const event of events) await calendar.addItem(event);
  return {};
})().then(resolve, (e) => resolve({ error: String(e) }));
