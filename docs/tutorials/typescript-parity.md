# An authored TypeScript checker

The [compound-types lesson](./compound-types) has a larger TypeScript capstone at
`examples/11-compound-types/typescript`. It combines lexical references, type
descriptors, generic substitution, and immutable flow records using current YL
syntax. The compiler and runtime remain unchanged.

This is an explicit language policy. Its choices do not change
[`std/types/structural`](/reference/standard-library#std-types-structural) or the
earlier lesson, which retains its smaller invariant-list policy.

A declared write type can remain a union while observed reads follow preceding
assignments:

```typescript
let value: number | string = 1;
let count: number = value;
value = "next";
let title: string = value;
```

The authored flow library keeps immutable states keyed by declaration identity.
A pure prefix fold reads earlier statement writes. Blocks and conditions supply
branch inputs and join their results. No mutable native TypeScript checker state
is introduced.

Type contributions, write restrictions, and syntax captures remain explicit.
Generic calls instantiate independently. Recursive named types use finite
identities and visited comparison pairs rather than infinitely expanding trees.

From the repository root:

```powershell
cargo run --example typescript
cargo test --test typescript_capstone --test typescript_functions --test typescript_type_model
```

The optional `scripts/check-typescript-parity.mjs` compares fixture acceptance
with TypeScript 7.0.2 under strict ES2022 checking. The independent
`scripts/check-typescript-type-model.mjs` compares assignment matrices. The
TypeScript installation is a development oracle; the checker itself is YL.

This is a tested subset, not complete TypeScript parity. Consult the capstone's
`README.md` for coverage and commands, and `BLOCKERS.md` for reproduced
constraints and remaining gaps before depending on a particular feature.
