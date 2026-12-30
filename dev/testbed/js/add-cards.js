// Adds people to the address book that a new profile has, as its New Contact form
// does, and renames those it has already. Argument: their names by address. Resolves
// with {} or {error}.
const [names, resolve] = arguments;
(async () => {
  const { MailServices } = ChromeUtils.importESModule("resource:///modules/MailServices.sys.mjs");

  // "Personal Address Book" in English.
  const book = MailServices.ab.getDirectory("jsaddrbook://abook.sqlite");
  for (const [address, name] of Object.entries(names)) {
    const known = book.cardForEmailAddress(address);
    const card = known ?? Cc["@mozilla.org/addressbook/cardproperty;1"].createInstance(Ci.nsIAbCard);
    card.displayName = name;
    card.primaryEmail = address;
    known ? book.modifyCard(card) : book.addCard(card);
    // What Gloda asks.
    if (MailServices.ab.cardForEmailAddress(address)?.displayName != name) throw new Error(`no card of ${address}`);
  }
  return {};
})().then(resolve, (e) => resolve({ error: String(e) }));
