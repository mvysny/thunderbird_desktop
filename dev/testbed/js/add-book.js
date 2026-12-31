// Makes a local address book, as New Address Book does, and imports a vCard into it.
// Arguments: the book's name and the vCard. Resolves with {} or {error}.
const [name, vCard, resolve] = arguments;
(async () => {
  const { MailServices } = ChromeUtils.importESModule("resource:///modules/MailServices.sys.mjs");
  const { VCardUtils } = ChromeUtils.importESModule("resource:///modules/VCardUtils.sys.mjs");
  const id = MailServices.ab.newAddressBook(name, "", Ci.nsIAbManager.JS_DIRECTORY_TYPE);
  MailServices.ab.getDirectoryFromId(id).addCard(VCardUtils.vCardToAbCard(vCard));
  Services.prefs.savePrefFile(null); // or only half a second later
  return {};
})().then(resolve, (e) => resolve({ error: String(e) }));
