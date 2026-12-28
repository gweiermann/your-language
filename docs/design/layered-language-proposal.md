# Separating syntax from language support

**Design draft. This is not a runnable example yet.** The current compiler supports
`extend node` for syntax-local checks. This draft proposes extending that mechanism
to IDE metadata, semantics, and backend mappings, adding `extend pattern`, and
supporting imports that register a module without importing names. Directory
imports would resolve to an explicit `index.yl` module.

The composition and import-ambiguity rules below are **agreed design decisions**.
The compiler support and runnable example still need implementation.

The goal is to read the grammar without first reading its editor configuration,
type rules, or host hooks. All layers still describe the **same declarations and
captures**. There are no replacement nodes, AST wrappers, or second grammars.

This is one layout to try, not a requirement for every example. Small examples
can keep everything together. Related layers can share a file when splitting
them would obscure the subject being taught.

## What changes for the reader

Today a number can have all its support beside its grammar:

```yl
export node Number = value: /[0-9]+/ {
    ide {
        example "42"
        highlightAs "number"
    }

    semantics {
        annotateWithType(self, Type::number)
    }

    backend {
        number(value)
    }
}
```

In the proposed layout, the syntax file contains just:

```yl
export node Number = value: /[0-9]+/
```

Each supporting module imports `Number` and extends that declaration. The entry
file explicitly lists which supporting modules are part of this language.

## Complete arithmetic example

The program `1 + 2 + 3;` has a number type and dispatches to the host's number,
addition, and program hooks. `001 + 2;` is also valid, but produces a style warning.
One operator is enough here to demonstrate the layout without introducing
unrelated scope or function machinery.

```text
layered-arithmetic/
├── yl.json
├── definition/
│   ├── language.yl
│   ├── syntax/
│   │   ├── arithmetic.yl
│   │   └── lexical.yl
│   ├── diagnostics/
│   │   ├── index.yl
│   │   └── numbers.yl
│   ├── semantics/
│   │   ├── index.yl
│   │   └── arithmetic.yl
│   ├── types/
│   │   └── values.yl
│   ├── backend/
│   │   ├── index.yl
│   │   ├── hooks.yl
│   │   └── arithmetic.yl
│   └── ide/
│       ├── index.yl
│       └── arithmetic.yl
└── programs/
    ├── addition.txt
    └── leading-zero.txt
```

The following sections give the full contents of every file. Core and standard
library functions are explicitly imported; this example introduces no hidden
user-authored helpers.

### `yl.json`

```json
{
  "entry": "./definition/language.yl",
  "files": ["programs/**/*.txt"]
}
```

### `definition/language.yl`

```yl
import { Program } from "./syntax/arithmetic"
import { Whitespace } from "./syntax/lexical"

import "./diagnostics"
import "./semantics"
import "./backend"
import "./ide"

entry Program {
    trivia Whitespace
}
```

The four bare imports are **proposed syntax**. They include those modules and
register their extensions without introducing names into this module. The
compiler collects them before resolving and validating the complete language;
their textual order is not an execution sequence. Loading the same resolved
module through two import paths must not apply its extensions twice.

Directory resolution is also **proposed**: `import "./diagnostics"` loads
`./diagnostics/index.yl`. Writing `import "./diagnostics/index"` explicitly would
load the same module. Each layer's index lists its own files, so the language
entrypoint does not need to change when that layer grows. These index modules
register support files; they do not implicitly re-export their declarations.

If both `diagnostics.yl` and `diagnostics/index.yl` are valid candidates for the
short import, compilation reports a structured ambiguity diagnostic. There is
no file-first or directory-first preference. Use `./diagnostics.yl` or
`./diagnostics/index` to identify the intended module explicitly. Conversely,
importing `./diagnostics` and `./diagnostics/index` when both resolve to the same
canonical module is ordinary repeated inclusion: it is deduplicated, not an
ambiguity, and does not apply the module's extensions twice.

There is deliberately no folder scanning or automatic registration. Removing
the IDE import would remove the explicit IDE metadata from the compiled language.
The syntax module never imports its support layers back again.

### `definition/diagnostics/index.yl`

```yl
import "./numbers"
```

### `definition/semantics/index.yl`

```yl
import "./arithmetic"
```

### `definition/backend/index.yl`

```yl
import "./arithmetic"
```

The backend mapping module imports its hook declarations normally, so this index
does not need to register `hooks.yl` a second time.

### `definition/ide/index.yl`

```yl
import "./arithmetic"
```

### `definition/syntax/lexical.yl`

```yl
export trivia Whitespace = /[ \t\r\n]+/
```

### `definition/syntax/arithmetic.yl`

```yl
export pattern PlusToken = "+"

export node Number = value: /[0-9]+/

export node Addition =
    left: Expression
    PlusToken
    right: Expression

export node Expression {
    node Addition

    node Number
}

export node Program =
    result: Expression
    ";"
```

The single recursive operator already has an implicit left-associative level;
there is no redundant one-member precedence block. Existing-node membership
means `Number` and `Expression::Number` are aliases for one canonical node.

### `definition/diagnostics/numbers.yl`

```yl
import { warn } from "core/diagnostics"
import { Number } from "../syntax/arithmetic"

extend node Number {
    checks {
        when value.matches(/^0[0-9]/) {
            warn("Avoid leading zeroes in decimal numbers.")
        }
    }
}
```

This is the existing check-extension concept. `value` is the capture declared
by the original node, not a new capture or a copied piece of syntax.

### `definition/types/values.yl`

```yl
export enum Type {
    number
}
```

The language owns its type catalogue. The standard library supplies the generic
type operations, rather than choosing the language's available types.

### `definition/semantics/arithmetic.yl`

```yl
import { children, first } from "core/query"
import { annotateWithType, restrictTypeTo, typeOf } from "std/types"
import { Number, Addition, Expression, Program } from "../syntax/arithmetic"
import { Type } from "../types/values"

extend node Number {
    semantics {
        annotateWithType(self, Type::number)
    }
}

extend node Addition {
    semantics {
        restrictTypeTo(left, Type::number, left)
        restrictTypeTo(right, Type::number, right)
        annotateWithType(self, Type::number)
    }
}

extend node Expression {
    semantics {
        annotateWithType(self, typeOf(first(children(self))))
    }
}

extend node Program {
    semantics {
        annotateWithType(self, typeOf(result))
    }
}
```

Adding semantics through extensions is proposed. Once attached, these rules
would participate in the ordinary dependency solver. File order would not make
the parent run before its children. The abstract family's inheritance rule is
the same operation that could have been written on `Expression` inline; it does
not add a wrapper to the public AST.

The operand restrictions are intentionally visible even though this tiny grammar
only produces numbers. Adding a string expression later would exercise the same
rules without changing the plain addition grammar.

### `definition/backend/hooks.yl`

```yl
export hook number(value)

export hook add(left, right)

export hook program(result)
```

### `definition/backend/arithmetic.yl`

```yl
import { number, add, program } from "./hooks"
import { Number, Addition, Program } from "../syntax/arithmetic"

extend node Number {
    backend {
        number(value)
    }
}

extend node Addition {
    backend {
        add(left, right)
    }
}

extend node Program {
    backend {
        program(result)
    }
}
```

Adding backend mappings through extensions is proposed. Each mapping is still
one hook invocation with unevaluated captures. The host chooses how to interpret,
transpile, or compile them. Splitting the mapping into a module does not introduce
automatic child execution. Abstract `Expression` has no separate hook: dispatch
selects the concrete number or addition that matched.

### `definition/ide/arithmetic.yl`

```yl
import { PlusToken, Number, Addition, Program } from "../syntax/arithmetic"

extend pattern PlusToken {
    ide {
        highlightAs "operator"
    }
}

extend node Number {
    ide {
        example "42"
        highlightAs "number"
    }
}

extend node Addition {
    ide {
        example "1 + 2"
    }
}

extend node Program {
    ide {
        example "1 + 2;"
    }
}
```

Pattern extensions and IDE metadata in extensions are proposed. The `PlusToken`
pattern provides a local grammatical role for highlighting the operator without
coloring an entire addition. As with inline IDE metadata, every explicit example
must parse as its target rule and satisfy the final language's syntax checks.

### `programs/addition.txt`

```text
1 + 2 + 3;
```

### `programs/leading-zero.txt`

```text
001 + 2;
```

## Agreed composition model

Extensions behave as if their contents had been written together on the original
declaration before compiling it to `.ylc`:

1. Resolve all reachable modules and extension targets to their canonical
   node or pattern identities.
2. Assemble each declaration's inline content and extension fragments into one
   combined declaration, retaining the source locations of every contribution.
3. Validate that combined declaration with the ordinary single-declaration rules.
4. Lower and compile the validated result into the executable language image.

The runtime does not register partial declarations or replay source extensions.
Neither import order nor file location gives an extension priority.

Checks, semantic rules, named groups, precedence, IDE metadata, and backend
mappings all follow this model. Multiple fragments are not an override mechanism:
duplicate or conflicting singleton properties and backend mappings are rejected
under the same rules as duplicates written together on one declaration. Named
group collisions and precedence errors likewise use ordinary validation, rather
than a separate extension-specific merge policy. Writing the same singleton
property twice does not become valid merely because its values are equal.

An extension still cannot replace, append, or redefine grammar. Its captures,
`self`, supported semantic facilities, and target restrictions come from the
original declaration exactly as they would for inline content. A pattern
extension does not gain node-only features by moving them to another file.

Contextual highlighting remains a separate case: an outer pattern can override
the highlighting of a wrapped pattern because these are distinct declarations
at different contextual levels. This is not two extensions competing to set the
same declaration's property.

## What the compiler would need

1. Bare module imports, with canonical module identity and registration once per
   compilation. They load declarations and extensions; they do not run hooks.
2. Directory imports resolving to `index.yl`, with the short directory path and
   explicit index path identifying the same module. Reject distinct valid file
   and directory candidates with a structured ambiguity diagnostic.
3. Extensions on both nodes and patterns, retaining the original declaration
   identity and resolving capture names against its original grammar.
4. Support for `ide`, `semantics`, and `backend` content in extensions. Assemble
   the combined declaration before normal validation and lowering; the runtime
   and LSP consume the compiled result without source-module registration.
5. The same validation for inline and external content: capture visibility,
   explicit examples, hook arity, supported semantic targets, duplicate
   properties, group collisions, and precedence conflicts.
6. Diagnostics that point to the contributing extension file as well as the
   original declaration where that context is useful.

This draft deliberately contains no grammar replacement, new AST shape, or new
type-library interface. It also does not imply that checks, semantics, and IDE
metadata must always be placed in different files.

## Implementation checks

The next experiment should make this example runnable and compare its behavior
with an inline version: accepted source, ASTs, checks, semantic facts, hook
dispatch, highlighting, and generated examples should agree. Source locations
should continue to identify the files where individual fragments were authored.

Negative tests should cover ambiguous imports, duplicate IDE properties and
backend mappings, invalid capture access, named-group collisions, and precedence
conflicts across fragments. Repeated imports of one canonical module should be
tested separately to establish that extensions are applied only once. Finally,
the serialized image should reload and produce the same behavior without reading
or registering the original extension files.
