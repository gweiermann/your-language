# TypeScript checking in authored YL

This capstone extends [compound types](../README.md) using the existing YL
grammar and semantic query APIs. The checker lives entirely in `definition/`.
The compiler, runtime, and bundled standard libraries are unchanged.

Prerequisites: lexical references, structural descriptors, and isolated generic
function inference from examples 06–11. This project composes those mechanisms
and adds TypeScript-specific rules as an explicit local policy.

From the repository root:

```powershell
cargo run --example typescript
cargo run -- project check examples/11-compound-types/typescript
cargo test --test typescript_capstone
```

Programs use `.txt` so the nearest `yl.json` selects this authored language in
the editor. `invalid-*.txt` fixtures must report semantic errors, except the
explicit reserved-word lexical test. Tests also
load the compiled `.ylc` through the public API before checking programs.

The optional differential test compares acceptance with TypeScript 7.0.2:

```powershell
npm install --prefix target/typescript-oracle --no-save --package-lock=false typescript@7.0.2
cargo build --bin yl
node scripts/check-typescript-parity.mjs
```

TypeScript is a development oracle only. Running the YL checker needs no
TypeScript installation. The report is written to
`target/typescript-parity/report.json`; it checks acceptance and semantic
rejection, rather than exact diagnostic wording.

The implemented subset includes:

| Area | Authored behavior |
| --- | --- |
| Types | Strict primitive, literal, union, intersection, structural object, array, tuple, function, constructor, enum, and recursive named descriptors. |
| Type declarations | Aliases, interfaces, generic constraints/defaults, indexed access, `keyof`, conditional types, mapped types, and common utility types. |
| Functions | Typed/default/optional/rest parameters, contextual arrows, generic inference, overloads, predicates, async functions, and `await`. |
| Classes | Inheritance, constructors, parameter properties, visibility, readonly fields, generic methods, and constructor initialization checks. |
| Expressions | Objects/spreads, arrays, member/index access, optional chains, assertions, `satisfies`, arithmetic, updates, and compound assignments. |
| Flow | Reassignment, strict null checks, `typeof`, equality/truthiness guards, discriminated unions, branch joins, and basic loops. |

For example, the declared write type stays a union while reads follow assignments:

```typescript
let value: number | string = 1;
let count: number = value;
value = "next";
let title: string = value;
```

The expected example result is acceptance of positive fixtures and authored
diagnostics for negative fixtures. The differential runner writes per-fixture
results and TypeScript diagnostics to its JSON report. The independent descriptor
matrix can be run with `node scripts/check-typescript-type-model.mjs`.
The descriptor matrix covers 6,084 ordered assignment pairs across 78 sampled
type shapes and agrees with TypeScript 7.0.2. This is finite differential coverage.

This is a tested subset, **not complete TypeScript parity**. Syntax and semantic
edge cases remain; see [BLOCKERS.md](./BLOCKERS.md) for reproduced constraints and
specific gaps. Passing sampled fixtures and assignment matrices does not prove
TypeScript conformance.

Validation snapshot (22 October 2026, working tree based on `340661d`): stock CLI
compilation, the 6,084-pair descriptor matrix, focused public-API/reload tests,
`cargo fmt --check`, Clippy with warnings denied, and the documentation build
passed. All 93 compiler/runtime/bundled-library files matched their baseline hashes.
The final aggregate Rust, fixture, project, and launcher runs did not finish
within the three-hour budget. The combined constructor fixture remained a
performance bottleneck. Partial fixture results are retained in
`target/typescript-parity/report.json`; these are not a completed differential run.
