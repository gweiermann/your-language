# Parity gaps and implementation constraints

This is a finite authored TypeScript checker, not complete TypeScript parity.
A TypeScript-valid program rejected here remains a gap even when other fixtures
pass. No compiler, runtime, or bundled standard-library changes are permitted.

## Reproduced implementation constraints

| Observation | Evidence and authored response |
| --- | --- |
| Recursive operations that emit contributions report `yl.operation_cycle`. | A recursive statement-sequencing probe reproduced this. Flow now uses a pure prefix fold over finite immutable write records. |
| An absent capture nested inside an optional sequence can report `semantic.missing_capture`. | `let value: number;` and an `if` without `else` exposed it. Explicit optional `VariableInitializer` and `ElseClause` patterns avoid the missing capture. |
| A large recursive helper graph can overflow the Windows CLI stack during compilation. | Named-type resolution and structural utilities exposed excessive inline expansion. Explicit block-return query-function bodies preserve pure query boundaries. The first module, `00-query-prelude.yl`, prepares shared query functions at shallow stack depth with an unused pure operation. This authored ordering workaround is resource-sensitive; no compiler source is changed. |
| Keyword lookbehind through a named grammar argument can exhaust parser work. | A roughly 1,280-byte utility fixture reached `parse.resource_limit`. A direct regex boundary passed it. Exact Unicode boundary expansion also increased compilation time; compact keyword boundaries retain exact Unicode recognition on identifiers. |
| Target module loading needs a consumer-provided module graph. | `core/query` exposes syntax and attachments, rather than filesystem/package resolution. This project checks one target source per analysis and does not perform Node/ESM package discovery or load `.d.ts` files. |
| Exhaustive recursive-union alternatives can exceed the query allocation budget. | A shallow JSON object containing a heterogeneous array exceeded the unchanged 16 MiB cumulative query allocation limit when acceptance used an eager filter. A short-circuit `find` stops after a compatible alternative and accepts the original fixture. |
| Repeated dynamic fact collection can become expensive across many constructors. | A combined constructor fixture exposed repeated global super-call scans. Base constructors now skip those checks; ordinary derived paths use their existing flow proof, and only terminating bodies collect syntactic super-call facts. Broad final-run timing remains a validation concern. |

These resource observations describe the Windows development run, rather than
new YL contracts. The public contracts remain under `docs/reference/` and
`docs/api/`.

## Known authored gaps

The following remain implementation work, rather than proven reasons to change
the compiler:

- Full JavaScript/TypeScript syntax, automatic semicolon insertion, generators,
  decorators, JSX/TSX, namespaces, and the complete ambient declaration grammar.
- Complete ECMAScript and DOM declaration libraries. Differential tests use
  TypeScript with `--strict --target ES2022 --lib ES2022`.
- General numeric and string escape normalization. TypeScript accepts
  `let value: 16 = 0x10;`, `let value: 1 = 1.0;`, and
  `let value: "a" = "\u0061";`; raw spelling can still distinguish those values
  in the authored model.
- Template literal types, conditional `infer`, mapped key remapping, unique
  symbol identities, and all details of homomorphic mapped modifiers.
- Computed enum initializers, numeric reverse maps, and enum merging.
- Complete flow analysis across loops, aliases, closures, exceptions, arbitrary
  nested mutation, and every definite-assignment rule.
- Full `var` hoisting and all declaration-merging edge cases.
- Some impossible comparisons and combinations of operator precedence need
  stricter diagnostics or grammar rules.
- Function-call spread, destructured or explicit `this` parameters, full generic
  inference, and TypeScript's method-specific parameter bivariance.
- Object-method `this` and nested ordinary-function receiver rules; abstract
  members, complete accessor semantics, member/constructor overloads, static
  blocks, and `#private`.
  Nonpublic constructors produce an explicit unsupported diagnostic.
- Complete expression-effect tracking and class field initializer execution order.
  In particular, `flag ? super() : super()` does not export its branch effects;
  direct calls, declaration initializers, and ordinary `if`/`else` paths are
  checked. Inherited fields are assumed initialized.
- Protected access checks do not yet enforce every restriction on the receiver's
  static type. `Awaited` handles the authored `Promise` descriptor rather than
  arbitrary structural thenables.
- Discriminant mutation and alias invalidation, `in`/`instanceof` flow guards,
  complete loop fixed points, and all unreachable-code/exception paths.
  Direct property writes conservatively reset the receiver's refinements;
  precise independent-property tracking and early loop exits remain incomplete.
  For example, a `while` body can still use a narrowing established before the
  loop even when an earlier iteration changes that value. A complete solution
  needs a loop fixed point rather than the current finite single-pass state.
- Interface override checks conservatively skip unresolved generic members;
  constraints and inherited generic relationships need more precise validation.
- Utility argument constraints conservatively skip unresolved parameter/deferred
  shapes. Primitive-library `Pick` keys enforce `PropertyKey` but cannot check
  every built-in member because those declaration libraries are incomplete.
- Recursive types that continually transform their type arguments can exhaust
  query resources; sampled recursive checks use stable argument identities.

Passing a sampled matrix does not establish full TypeScript conformance.
