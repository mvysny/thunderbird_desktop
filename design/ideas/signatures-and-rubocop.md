# RBS signatures and rubocop, as in the other gems

tuile and virtui write types once, as YARD tags, have sord compile them to `sig/*.rbs`, and fail the check on
any warning; rubocop runs beside it. This gem has the tags (YARD counts nothing undocumented) but nobody has
checked them.

- Expect work on `Data` members, which need `@!attribute` tags where the comments list them as bullets, and on
  the untyped constants.
- `Style/DataInheritance`: these classes are `X = Data.define(…) do`, tuile's `class X < Data.define(…)`. Pick
  one.
