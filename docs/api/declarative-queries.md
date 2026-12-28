# Declarative attachment queries

Declarative semantics describe contributions to an analysis-local attachment store. Queries compose those contributions through identities, nested tuple keys, callbacks, and conditional operations. The engine discovers producers from the compiled language and committed syntax occurrences; language authors do not provide producer lists or dependency metadata.

## Identities and keys

`self` is the current node or pattern occurrence only inside its `semantics` block. Operations have no implicit caller occurrence: pass it as an argument. An operation may explicitly name a formal parameter `self`; that parameter is an ordinary lexical binding. Unbound `self` in an operation, including defaults and callbacks, is a definition error. Captures carry their original syntax identities and source information. Repeated captures are lists, optional captures can be `absent`, and patterns retain identities without adding AST wrappers.

```yl
import { contribute, get } from "core/query"

symbol type
symbol number

node Number = value: /[0-9]+/
{
    semantics {
        contribute((self, type), number)
    }
}
```

Keys can be identities, symbols (including qualified enum variants), text, booleans, integers produced by `length`, or nested tuples containing those values. Text and symbols remain distinct even when their spellings match. A tuple containing `absent` cannot identify an attachment, so its lookup returns `absent`. A pending key component keeps the lookup pending.

## Explicit targets and absent query paths

```yl
operation annotateNumber(target) {
    contribute((target, type), number)
}

node Number = /[0-9]+/ {
    semantics { annotateNumber(self) }
}
```

Operations evaluate their bodies even when an argument is `absent`. Only the expressions and contributions that depend on absence end without a result. Other actions in that operation continue. Optional arguments therefore do not need presence guards just to suppress an annotation.

Ordinary query primitives propagate top-level `absent`. A pending input stays pending and retains its dependencies; it never becomes absence merely because evaluation has not finished. A key containing absence at any nested tuple position suppresses its lookup or contribution. Ordinary tuples and lists retain optional absent slots as data.

Absence can still be inspected deliberately: `isPresent(absent)` is false, `isList(absent)` is false, `equal` compares absence explicitly, and `values(absent)` returns an empty list. `choose` evaluates only its selected branch, but an absent condition returns `absent`; negating absence also returns absence. An absent `when` condition activates neither branch.

For callbacks, `find` continues after an absent result, `map` preserves absent positions, `filter` excludes an absent predicate result, and `every` returns `absent` if a required predicate is absent. These rules preserve positional parameter and annotation lists.

## Positional access

Use square brackets to read a zero-based position from a tuple or list. Access can be chained and applies to captured lists, local definitions, operation results, and callback parameters:

```yl
import { contribute, map } from "core/query"

symbol selected
symbol labels

operation second(value) = value[1]

node Program = "example" {
    semantics {
        pair := ("name", ("Ada", "Lovelace"))
        contribute((self, selected), second(pair)[0])
        contribute((self, labels), map([pair], item => item[0]))
    }
}

entry Program
```

The selected value is `"Ada"`; the labels value is `["name"]`. The access expression retains the selected value's syntax identity and source information when the element is a capture.

An empty collection or an index outside its bounds returns `absent`, just like `first` and `last` on an empty collection. An absent receiver stays absent; a pending receiver keeps its dependencies pending. A non-collection receiver produces a structured query type diagnostic.

An index must be a nonnegative integer literal between `0` and `4294967295`. Dynamic indexes and numeric literals are not introduced by this syntax. `length(collection)` independently returns a nonnegative integer value for lists and tuples; `text(length(collection))` converts that count to text. Existing `first`, `last`, and `tail` operations remain available. List literals still use brackets with comma-separated values, for example `[pair, pair]`; positional access follows its receiver, as in `pair[0]`.

## Immutable local definitions and operation results

Use `:=` to give a name to a dependency-tracked expression. The name is immutable; its value can remain pending until its dependencies settle. Textual order does not impose execution order, and sibling definitions can refer to one another. Duplicate definitions and unresolved definition cycles are errors.

Reads retain the definition's query context, including visibility-sensitive queries such as `getEarlier`; reading the value from a later group cannot change that context. Named groups can read surrounding definitions and introduce their own local names. Actions in a definition, argument, or default argument remain tracked even when its value is unused, while repeated reads do not repeat those actions.

```yl
import { connectReference } from "std/references"
import { annotateWithType, typeOf } from "std/types"

node Reference = name: Name {
    semantics {
        ref := connectReference(self, name)
        inferredType := typeOf(ref)
        annotateWithType(self, inferredType)
    }
}
```

An operation can combine tracked actions with a result. A single top-level `return` defines that result; it is not an imperative early exit. The operation's actions remain active even when the returned value is unused. Local definitions inside a guarded branch are scoped to that branch.

```yl
import { contribute } from "core/query"

operation attachAndRead(target, value) {
    contribute((target, metadata), value)
    return value
}
```

`when` enables contributions while its condition is true. It waits for pending inputs; false disables the branch. Use the same keyword in syntax-local `checks` blocks, whose conditions inspect parsed captures rather than semantic queries.

## Core primitives and authored libraries

`core/` modules expose engine capabilities that cannot be implemented as ordinary YL operations. `std/` modules are reusable authored YL libraries. Import diagnostic operations explicitly:

```yl
import { error, warn, hint } from "core/diagnostics"
```

They emit errors, warnings, and informational hints respectively. There are no implicit diagnostic names. Import aliases and namespace imports remain general module capabilities; documentation uses descriptive direct exports consistently.

## Contributions and lookup

| Operation | Behavior |
| --- | --- |
| `contribute(key, value)` | Register one tracked contribution. An absent key or value contributes nothing. |
| `contributeAll(key, values)` | Register each distinct element of a list from one producer. |
| `get(key)` | Wait for relevant producers, then return the unique value or `absent`. Two different producers conflict even when their values are equal. |
| `getEarlier(key)` | Read the unique contribution scheduled before the current action, applying the same source order, named groups, precedence and boundaries as host scheduling. |
| `getAll(key)` | Wait for relevant producers, then return all contributed values in deterministic producer order. |
| `facts(key)` | Read the currently available distinct values during fixed-point propagation. This is an approximation, not a final lookup. |

Reevaluation updates the same producer's contribution rather than appending another copy. Producers include contributions inside guarded branches that have not yet settled. A known key is not sufficient to conclude that a missing value is absent.

## Ancestry and expression callbacks

`ancestors(value)` returns enclosing syntax occurrences, nearest first, excluding the supplied occurrence. Terminal captures start with their containing occurrence.
`children(value)` returns the directly nested committed syntax occurrences. An abstract expression family can explicitly inherit a member's type by querying its first child; this is authored language behavior.

`find(values, item => expression)` returns the first present callback result. An absent result continues the search; a pending result waits rather than skipping to an outer answer. Exhausting the list returns `absent`. This is a first-result query, rather than a boolean predicate search.

```yl
find(ancestors(self), ancestor =>
    get((get((ancestor, scope)), declarations, text(name)))
)
```

The inner lookup reads a scope identity. The outer lookup uses that identity, a metadata-channel symbol, and the fixed name text. The callback has a lexical parameter, can read surrounding captures, and can compose other callbacks. It cannot perform contribution actions.

## Conditions and diagnostics

```yl
import { error } from "core/diagnostics"

operation requireName(name) {
    when !isPresent(resolve(name)) {
        error("Unknown name '${name}'", name)
    }
}
```

`when` requires a boolean condition and supports an optional `else`. A pending condition keeps its possible contributions pending. A settled false condition rules its branch out. `match` selects the first matching case for each Cartesian combination of explicit alternative values and requires a final wildcard case in action blocks. Value-producing matches may omit the wildcard when their boolean or enum cases are exhaustive; open domains need a fallback. Branches may contribute values or emit diagnostics. Rereading a matched expression inside its branch yields that combination's selected member, including inside nested matches; unmatched alternatives do not become type contributions through a branch reread.

The optional second diagnostic argument selects source syntax to underline; a third argument selects a related source location. Diagnostic messages can interpolate semantic expressions; pending interpolation values delay emission. Diagnostics belong to the evaluating occurrence and reflect its settled branch, so intermediate diagnostics do not accumulate across propagation rounds.

## Data operations

The standard query primitives operate on ordinary immutable values:

- `text(value)`, `isPresent(value)`, and `equal(left, right)`.
- `length(values)`, `first(values)`, `last(values)`, `tail(values)`, `isList(value)`, `hasMultiple(values)`, `contains(values, value)`, and `unique(values)`.
- `isSubset(left, right)` compares list membership.
- `map(values, item => expression)` preserves positions; `filter(values, item => predicate)` retains matching values; `every(values, item => predicate)` evaluates boolean predicates.
- `keys(fields)` and `lookup(fields, key)` work on lists of two-element key/value tuples. Duplicate matching keys are diagnosed by `lookup`.
- `concat(values)` combines a list of strings; `flatten(values)` combines one list nesting level.
- `choose(condition, thenValue, elseValue)` evaluates only the selected expression.
- `alternatives(values)` represents distinct possible values for distributed matches. `values(value)` exposes these candidates, wraps an ordinary compound value as one candidate, and maps `absent` to an empty list.
- `zip(left, right)` pairs list positions up to the shorter list's length. Languages requiring equal arity should check that policy before zipping.

These functions do not establish target-language type rules. A struct description can be an ordinary value such as `[("x", number), ("y", number)]`; an authored operation decides whether exact equality, required-field membership, or field-type compatibility is appropriate.

## Hypothetical evaluation

```yl
hypothetical(
    (functionIdentity, returnType),
    [((functionIdentity, parameterTypes), argumentTypes)]
)
```

Each assumption is a `(key, value)` tuple. Only those explicitly supplied read keys are overridden. An assumption replaces every contribution to its key; assuming `absent` removes them, so `getAll` returns an empty list there. The engine recalculates the requested answer's dependent contributions in an isolated evaluation, retaining captured outer identities. It does not copy or traverse an AST as a substitute for type relationships.

Original contributions and diagnostics remain unchanged. Pure YL operations compose safely in this calculation. Native lifecycle operations cannot appear inside declarative query expressions or branches; arbitrary external actions cannot be rolled back by discarding attachment state.

## Producer discovery and cycles

Lookup considers contributions in guarded branches before reporting final absence. Language authors describe the contributions and their dependencies; they do not enumerate producers or schedule retries.

`get` and `getAll` await final results. A cycle that depends on final presence or absence produces a dependency diagnostic. Positive accumulation can use `facts` with `contributeAll` and reach a fixed point. `facts` must not be mistaken for a completed lookup; negative or oscillating equations are rejected when propagation fails to converge. Hypothetical evaluation has the same convergence requirement.

A settled contribution or answer, including a final `absent`, never changes in a later round, and it does not depend on the order in which producers are evaluated. These guarantees are [proven in Lean](https://github.com/gweiermann/your-language/tree/main/proofs) for a model of the engine, which a test compares with the implementation.

## Rust and compiled artifacts

Use `SemanticEngine::compile`, optional `.ylc` serialization/reload, and `SemanticEngine::analyze`. Results include syntax occurrences, structured diagnostics, and `SemanticGraph.query_entries`, with normalized keys, values, producer IDs, and original source spans.

All newly compiled languages use the format described in [compiled artifacts](/api/artifacts). Reload validates bindings, captures, primitive arities, branch structure, owner references, and resource limits.

The CLI's `yl language <language.ylc> check <source> [--json]` evaluates declarative semantics and supports both source-underlined diagnostics and machine-readable diagnostics. `parse_named` remains the syntax-only Rust API; use `SemanticEngine` for semantics.

See the [authored scopes tutorial](/tutorials/declarative-scopes) for a complete language.

## Authored function relationships

The `examples/10-declarative-functions` language keeps type symbols in its own `types.yl` module and type rules in `typing.yl`. It contains no native reference or type adapter.

```javascript
identity(42);
identity("hello");

function identity(value) {
    return value;
}
```

The two calls have types `number` and `string`. The original function's unresolved parameter and return remain `unknown`. Parameter types are attached to the resolved function declaration's public signature and addressed by parameter name. A function body stores its return information at `(self, returnType)` rather than acquiring a block type.

```shell
cargo run -- compile examples/10-declarative-functions/definition/language.yl -o target/query-functions.ylc
cargo run -- language target/query-functions.ylc check examples/10-declarative-functions/programs/identity.txt
cargo test --test declarative_functions
```

The integration tests verify separate parameter positions, nested hypothetical calls, unchanged original signatures, and authored arity diagnostics. This example illustrates the generic query mechanism; the Mini TypeScript example now uses the same authored canonical libraries. Neither example claims complete TypeScript or unrestricted generic inference.

`hypotheticalAll` returns all final contributions without forwarding diagnostics. `hypotheticalChecked` also forwards demanded authored diagnostic contributions. Assumptions can optionally carry a third source-origin value for precise caller underlines. Ordinary `hypothetical` and `hypotheticalAll` leave speculative diagnostics isolated. All modes preserve original contributions and use analysis-local memoization.

Propagation is limited to 256 rounds, or eight per contribution in larger programs. Compound query values are bounded to 16,384 retained nodes, 128 nesting levels and one MiB of owned text per collection. Builders enforce limits before another propagation round can clone growing values. Cyclic compound construction reports a structured resource or nonconvergence diagnostic. Match distribution is limited to 4,096 combinations.

## Pure functions and recursive value matches

Pure block-bodied and recursive operations compile to indexed function bodies, with explicit parameter bindings. Simple expression wrappers may be expanded into the calling instruction graph. They may call one another recursively. Value-producing `match` expressions return the selected arm; boolean and enum pattern sets must be exhaustive, or end with a wildcard fallback. `&&` and `||` short-circuit in value expressions, with `!` binding tighter than `&&`, then `||`.

```yl
import { isPresent, tail, concat } from "core/query"

operation join(parts) = match (isPresent(parts[0])) {
    false => "",
    true => concat([parts[0], join(tail(parts))])
}
```

A selector that is pending keeps the match pending. Explicit alternative values distribute over Cartesian selector combinations, retaining branch-local selections. Function parameters establish fresh lexical evaluation frames; a recursive call cannot accidentally inherit its caller's parameter-specific branch choices.

Recursive computations cannot contribute facts, emit diagnostics, or invoke native lifecycle effects. Unused definitions are checked too. Effectful operations remain separately discovered actions. Pure calls preserve their order, branch, and hypothetical contexts. Revisited argument cycles report `query.recursion`; bounded work, depth, and value sizes can report `query.resource`.

See the [structural types tutorial](/tutorials/compound-types) for recursive comparisons and source-aware diagnostic type contributions implemented in YL.

## Authoring reliable queries

Use structured tuple keys with stable namespace symbols, for example
`(declaration, typeSlot)`, instead of encoding several identities into one string.
Keep the same key shape in writers and readers. Pass captures and context into
operations explicitly, and extract repeated pure expressions into reusable
operations. These conventions make dependencies visible and definitions easier
to compose; they do not guarantee a particular execution time.

Queries preserve pending inputs and do not mistake them for absence. Guarded
contributions remain possible until their conditions settle. Hypothetical
assumptions remain isolated from the original analysis. Caching and scheduling
are engine responsibilities and do not change these guarantees. Dynamic keys
are supported conservatively; a language should not rely on them being as cheap
as a direct lookup. Source edits currently require complete program analysis.
