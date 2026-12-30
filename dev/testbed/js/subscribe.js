// Adds a network calendar, as the New Calendar dialog does. Arguments: its name,
// its URL, how many events it has, and whether to turn on its Offline Support.
// Resolves once they are loaded, and with that on, stored: with {} or {error}.
const [name, url, count, offline, resolve] = arguments;
(async () => {
  const { cal } = ChromeUtils.importESModule("resource:///modules/calendar/calUtils.sys.mjs");
  const { setTimeout } = ChromeUtils.importESModule("resource://gre/modules/Timer.sys.mjs");

  const created = cal.manager.createCalendar("ics", Services.io.newURI(url));
  created.name = name;
  created.setProperty("cache.enabled", offline);
  cal.manager.registerCalendar(created);

  // With Offline Support on, another object than the created one.
  const calendar = cal.manager.getCalendarById(created.id);
  let loaded = 0;
  await new Promise((ok, fail) => {
    setTimeout(() => fail(new Error(`${name}: ${loaded} of ${count} events`)), 30000);
    // Told of only once the cache has them all.
    const ignored = () => {};
    calendar.addObserver({
      QueryInterface: ChromeUtils.generateQI(["calIObserver"]),
      async onLoad() {
        loaded = (await calendar.getItemsAsArray(Ci.calICalendar.ITEM_FILTER_ALL_ITEMS, 0, null, null)).length;
        if (loaded >= count) ok();
      },
      onError: (_calendar, code, message) => fail(new Error(`${name}: ${message} (${code})`)),
      onStartBatch: ignored, onEndBatch: ignored, onAddItem: ignored, onModifyItem: ignored,
      onDeleteItem: ignored, onPropertyChanged: ignored, onPropertyDeleting: ignored,
    });
  });
  return {};
})().then(resolve, (e) => resolve({ error: String(e) }));
