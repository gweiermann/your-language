# Proofs about the query engine

A model in [Lean 4](https://lean-lang.org) of how YL settles declarative queries,
and proofs that the answers can be relied on. The model covers the path from a
rule's expressions to final contributions: evaluation, distributed matches,
footprints, lookups, propagation rounds, skipping, and hypothetical queries.

The contract it formalises is
[Declarative attachment queries](../docs/api/declarative-queries.md); the
implementation is `src/semantics/queries.rs`.

## Run it

Install [elan](https://github.com/leanprover/elan). It reads the Lean version from
`lean-toolchain`; there are no other dependencies.

```sh
cd proofs
lake build                        # checks every proof
lake env lean YL/Axioms.lean      # lists the axioms the theorems rest on
```

The second command prints only `propext`, `Classical.choice` and `Quot.sound`,
the axioms of Lean itself.

## What is proven

A *store* holds the state and the footprint of every rule. A *run* starts with
everything waiting; each step computes any selection of states and footprints
again. A *solution* is a store that no step changes.

| Question | Theorem |
| --- | --- |
| Can a settled contribution still change? | No: `Run.later`, `Engine.evalRule_stable` |
| Can "absent" turn out to be wrong later? | No, a final answer holds in every later round and every solution: `Run.answer_final` |
| Could a rule write a key its footprint left out? | No: `Engine.footprint_covers`. Footprints only shrink: `Engine.footprint_anti` |
| Does `getAll` find every contribution? | Yes, and nothing else: `Solution.found` |
| Does the order of evaluation matter? | No, all runs that end agree on settled rules and final answers: `Run.agree` |
| May unchanged rules be skipped? | Yes, if the lookups they made have the same answers: `Engine.evalRule_unchanged` |
| May a hypothetical query run only the rules it needs? | Yes, its final answers are those of the whole program: `Engine.hypothetical_sound` |
| Is the overlap test of two key patterns exact? | Yes: `Pat.overlaps_iff` |
| Is something reported as waiting without a reason? | No, it waits for `facts`, a conflict, or another unsettled rule: `Solution.waits_for`. Without such a cycle everything settles: `Solution.settles` |
| Does the loop stop at a solution, by a run? | Yes: `Engine.settle_solution`, `Engine.settle_reached` |

`waits_for` and `settles` speak about rules that did not fail and whose operations
answer. A hypothetical query is such an operation once its own run is settled, and
the same theorems describe that run.

## How the model maps to the engine

| Lean | Rust |
| --- | --- |
| `Value`, `Key`, `Pat` | `SemanticValue`, `QueryKey`, `Pattern` |
| `Rule`, `State`, `Leaf` | `Producer`, `ProducerState` and its `leaves()` |
| `eval`, `evalKey` | `eval_inner`, `eval_key` |
| `evalRule` | `evaluate_producer` |
| `look` | `lookup_visible` |
| `branches`, `footprint`, `absExpr` | `possible_branches`, `infer_footprints`, `abstract_expr` |
| `settle` | the propagation loop |

The model relies on two properties of the compiler: equal expressions of one
program share one number, and lambda parameters are named by nesting depth.

## Is the model the engine?

The proofs are about the model. `Differential.lean` connects the two: it generates
random programs, settles them in the model and prints them as YL source with the
expected results. `tests/query_model.rs` compiles each one and compares every rule.
A small selection runs with `cargo test`. To compare more:

```sh
(cd proofs && lake exe differential 0 5000) > /tmp/programs.jsonl
QUERY_MODEL=/tmp/programs.jsonl cargo test --test query_model
```

After changing the engine, run this with fresh seeds (the first number). When the
two disagree, find out which one breaks the contract before changing either.

Not compared: programs whose result depends on a hypothetical query without a
final answer. The engine evaluates only the rules such a query needs, so an
unfinished result may legitimately differ. An endless regress of hypothetical
queries is `query.hypothetical_cycle` in the engine.

## What is not covered

- **Whether the loop ends.** Growing or oscillating `facts` need not converge; the
  engine reports `query.nonconvergent` or `query.resource`.
- **Intermediate values of `facts`.** They are approximations by definition; the
  theorems speak about final answers.
- **The parser and compiler**, source spans and the text of diagnostics.
- **The indexes** that preselect candidates, and resource limits. Rust tests compare
  the engine with and without its indexes and caches.
- **Native semantics** (host hooks written in Rust).

## Files

| File | Content |
| --- | --- |
| `YL/Value.lean`, `YL/Pattern.lean` | Values, keys, key patterns |
| `YL/Eval.lean`, `YL/Engine.lean` | Evaluation, rules, lookups, footprints |
| `YL/Stable.lean`, `YL/Branches.lean`, `YL/Footprint.lean` | Settled results stay; footprints cover every later write |
| `YL/Settle.lean`, `YL/Progress.lean` | Runs and solutions; what is allowed to wait |
| `YL/Cache.lean`, `YL/Memo.lean` | Skipping, hypothetical queries, the executable loop |
| `Differential.lean` | Random programs for the Rust test |
