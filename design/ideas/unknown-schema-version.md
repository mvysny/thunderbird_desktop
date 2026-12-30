# When Thunderbird changes its stores: carry on, or refuse?

A new Thunderbird may change Gloda's tables or the calendar's. Today a missing table or column in Gloda
raises `Gloda::UnsupportedSchema`, on the first query that needs it; the calendar still lets a raw
`SQLite3::SQLException` out; and nobody looks at the version number.

Lean: **warn and carry on when only the number is new, and refuse when something we use is missing.**
Refusing on the number would switch mail off for every user on the day Thunderbird bumps it, most often
for a change that doesn't concern us. Carrying on in silence would hide a column that kept its name and
changed its meaning.

- Check once per snapshot, not per query: the version, then the columns the queries name.
- The calendar gets the same error, so `UnsupportedSchema` moves out of `Gloda`.
- `health` (`api-returns-data.md`) reports the version beside those we know.

Open: `Q_changed_meaning`: the columns are there but mean something else, say a date in milliseconds. Only
a test on that version finds it (`version-matrix.md`).
