# A forwarded mail lists the same attachments as Thunderbird would

Somebody forwards you a "Mail delivery failed", as an attachment. `ForwardedMail` lists two attachments in it:
`Part 1.2`, which is the server's report for machines, and then the mail that came back. Open the same "Mail
delivery failed" in your own inbox, and Thunderbird lists the returned mail alone. So the returned mail is number
2 in one place and number 1 in the other.

The same goes for a forwarded signed mail, which lists its signature, for a picture that the HTML shows by its
`Content-Location` (`<img src="logo.gif">`) and not by a `cid:`, and for a few rarer ones. What each lists is
in [`design/thunderbird.md`](../thunderbird.md), "What `attachmentInfos` lists", with the differences under
"`ForwardedMail` still differs".

**It can wait:** each number still opens the part that is shown beside it. The list is only longer than it should
be, or a name is another one.

## To decide or measure

- `Q_real_signature`: 162.0 and 153.7.0 seemed to differ on the attachments beside a signed text, but the
  signatures were made up. A mail with a real one, PGP and S/MIME, comes first. If the two still differ, which one
  to follow?
- `Q_hide_or_mark`: hide what Gloda hides, as an unnamed picture? In Thunderbird the user sees that in the mail's
  text; a caller of this gem would no longer learn of it.
- `Q_single_file`: a mail that is just one unnamed file has no name or `attachment.txt` in Gloda. Is `Part 1` not better?

## Also here: what is inside a file that an old Apple program sent as a pair

Somebody forwards you a mail from an old Apple Mail, with another mail attached to it, `f.eml`, which has a PDF.
Apple Mail sends a file as a `multipart/appledouble`: a resource fork, then the file. The `.eml` opens as
attachment `1.1`, but the PDF in it doesn't as `1.1.1`: `NoSuchAttachment`, "attachment 1.1 is not a
forwarded email", which is false. An encrypted `s.p7m` sent so gives its ciphertext, not the error that it is
encrypted. Seen on a `FakeProfile`, 2026-12-30; close to nobody will meet it.

Both go by the listed type, which is `multipart/appledouble` for Apple Mail's form, and not by the file's own
(`Mailbox#inside` and `#decode`). The fix, not tried: `decode` also refuses a part whose own type is an encrypted
one, and `inside` also takes a pair whose file is a `message/rfc822`. `content_type` stays Gloda's.
