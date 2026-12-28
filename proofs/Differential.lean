import YL.Memo

/-!
# Random programs for the real engine

Generates programs, settles them in the model and prints them as YL source with
the answers the model expects, one JSON object per line. The Rust test
`tests/query_model.rs` compiles each program and compares every rule.

    lake exe differential <seed> <count> [<nesting>]

`nesting` (1 by default) is how deep the model follows hypothetical queries inside
hypothetical queries. Each level multiplies the time by the evaluations of a run.

A program is left out when the model has no opinion about it: it does not settle,
or it depends on a hypothetical query without a final answer. The engine only runs
the rules such a query needs, and `Engine.hypothetical_sound` promises the same
result for final answers alone.
-/

namespace YL

deriving instance BEq for Node

/-! ## Operations -/

inductive Op where
  | not | first | last | tail | length | hasMultiple | alternatives | contains | unique | concat
  | hypothetical | hypotheticalAll
  | isPresent | equal | values
  deriving DecidableEq, Repr, Inhabited

def Op.all : List Op :=
  [.not, .first, .last, .tail, .length, .hasMultiple, .alternatives, .contains, .unique, .concat,
    .hypothetical, .hypotheticalAll, .isPresent, .equal, .values]

def Op.number (op : Op) : Nat := Op.all.idxOf op

def Op.name : Op → String
  | .not => "!" | .first => "first" | .last => "last" | .tail => "tail" | .length => "length"
  | .hasMultiple => "hasMultiple" | .alternatives => "alternatives" | .contains => "contains"
  | .unique => "unique" | .concat => "concat" | .hypothetical => "hypothetical"
  | .hypotheticalAll => "hypotheticalAll" | .isPresent => "isPresent" | .equal => "equal"
  | .values => "values"

def texts : List Value → Option String
  | [] => some ""
  | .atom (.text t) :: vs => (texts vs).map (t ++ ·)
  | _ => none

def assumptions : List Value → Option (List (Key × Value))
  | [] => some []
  | .tuple [k, v] :: rest =>
    match k.address, assumptions rest with
    | .key k, some as => if (as.lookup k).isSome then none else some ((k, v) :: as)
    | _, _ => none
  | _ => none

def ready (v : Value) : Res Value := .val v false
def truth (b : Bool) : Res Value := ready (.atom (.bool b))

/-- `query` answers hypothetical queries. -/
def apply (query : Bool → Key → List (Key × Value) → Res Value) (number : Nat)
    (args : List Value) : Res Value :=
  match Op.all[number]?, args with
  | some .not, [.atom (.bool b)] => truth !b
  | some .first, [.list vs] | some .first, [.tuple vs] => ready (vs.headD .absent)
  | some .last, [.list vs] | some .last, [.tuple vs] => ready (vs.getLastD .absent)
  | some .tail, [.list vs] | some .tail, [.tuple vs] => ready (.list vs.tail)
  | some .length, [.list vs] | some .length, [.tuple vs] => ready (.atom (.int vs.length))
  | some .hasMultiple, [.list vs] => truth (vs.length > 1)
  | some .alternatives, [.list vs] =>
    match dedupe vs with
    | [] => ready .absent
    | [v] => ready v
    | vs => ready (.alts vs)
  | some .contains, [.list vs, v] => truth (v ∈ vs)
  | some .unique, [.list vs] => ready (.list (dedupe vs))
  | some .concat, [.list vs] =>
    match texts vs with
    | some t => ready (.atom (.text t))
    | none => .error
  | some .isPresent, [v] => truth (v ≠ .absent)
  | some .equal, [v, w] => truth (v = w)
  | some .values, [.absent] => ready (.list [])
  | some .values, [.alts vs] => ready (.list vs)
  | some .values, [v] => ready (.list [v])
  | some .hypothetical, [k, .list as] | some .hypotheticalAll, [k, .list as] =>
    match k.address, assumptions as with
    | .absent, _ => ready .absent
    | .key k, some as => query (number = Op.hypotheticalAll.number) k as
    | _, _ => .error
  | _, _ => .error

/-! ## Programs -/

structure Program where
  nodes : Array Node := #[]
  closed : Array Bool := #[]
  rules : Array Rule := #[]
  source : String := ""
  deriving Inhabited

def follow : Nat := 0
def join : Nat := 1
/-- Parameters are numbered from here; callbacks by their nesting depth. -/
def startParam : Nat := 100
def stepsParam : Nat := 101
def partsParam : Nat := 102
def limit : Nat := 40

instance : Inhabited Engine :=
  ⟨⟨⟨fun _ => default, fun _ => [], fun _ => 0, fun _ => false, fun _ _ => .error⟩, [], [], 0, 0⟩⟩

partial def Value.nodes : Value → Nat
  | .tuple vs | .list vs | .alts vs => vs.foldl (fun n v => n + v.nodes) 1
  | .atom (.text t) => 1 + t.length
  | _ => 1

def small (T : Store) (n : Nat) : Bool :=
  (List.range n).all fun q => (T.state q).leaves.all fun
    | .waiting => true
    | .wrote _ vs => vs.foldl (fun n v => n + v.nodes) 0 < 400

/-- Rounds that stop early when values keep growing. -/
def run (E : Engine) : Nat → Store → Option Store
  | 0, _ => none
  | n + 1, s =>
    let t := E.next s
    if E.unchanged s t then some t
    else if small t E.rules.length then run E n t else none

/-- The engine of a program. `undecided` is what a hypothetical query yields where
the model does not decide: past the nesting limit, without a solution, or without a
final answer. -/
partial def engine (p : Program) (bodies : Nat → ExprId) (undecided : Res Value) (nesting : Nat)
    (assumed : List (Key × Value)) : Engine :=
  { lang :=
    { node := fun e => p.nodes[e]?.getD (.lit .absent)
      params := fun f => if f = follow then [startParam, stepsParam] else [partsParam]
      body := bodies
      closed := fun e => p.closed[e]?.getD false
      op := apply fun all k as =>
        if nesting = 0 then undecided
        else
          let E := engine p bodies undecided (nesting - 1) (as ++ assumed)
          match run E 12 .start with
          | none => undecided
          | some T =>
            match E.look T (if all then .getAll else .get) none k with
            | .val v false => .val v false
            | _ => undecided }
    rules := p.rules.toList
    assumed := assumed
    fuel := 120
    depth := 24 }

/-! ## Rendering -/

def quote (s : String) : String := "\"" ++ s ++ "\""

partial def Value.show : Value → String
  | .absent => "absent"
  | .atom (.text t) => quote t
  | .atom (.bool b) => toString b
  | .atom (.int n) => toString n
  | .atom (.identity n) => s!"#{n}"
  | .atom (.symbol s) => s
  | .tuple vs => "(" ++ ", ".intercalate (vs.map Value.show) ++ ")"
  | .list vs => "[" ++ ", ".intercalate (vs.map Value.show) ++ "]"
  | .alts vs => "{" ++ ", ".intercalate (vs.map Value.show) ++ "}"

def varName (x : Nat) : String :=
  if x = startParam then "start" else if x = stepsParam then "steps"
  else if x = partsParam then "parts" else s!"item{x}"

partial def render (p : Program) (e : ExprId) : String :=
  let go := render p
  let args (es : List ExprId) := ", ".intercalate (es.map go)
  let callback (name : String) (xs : ExprId) (x : Nat) (b : ExprId) :=
    s!"{name}({go xs}, {varName x} => {go b})"
  match p.nodes[e]! with
  | .lit v => v.show
  | .var x => varName x
  | .alias e | .binding _ e => go e
  | .tuple es => s!"({args es})"
  | .list es => s!"[{args es}]"
  | .index e i => s!"{go e}[{i}]"
  | .read kind k =>
    let name := match kind with
      | .get => "get" | .getAll => "getAll" | .facts => "facts" | .earlier => "getEarlier"
    s!"{name}({go k})"
  | .strict 0 es => s!"!{args es}"
  | .strict f es | .inspect f es => s!"{(Op.all[f]!).name}({args es})"
  | .choose b y z => s!"choose({args [b, y, z]})"
  | .find xs x b => callback "find" xs x b
  | .every xs x b => callback "every" xs x b
  | .map xs x b => callback "map" xs x b
  | .filter xs x b => callback "filter" xs x b
  | .select inputs rows =>
    let row (r : Row) :=
      ", ".intercalate (r.1.map fun | none => "_" | some e => go e) ++ s!" => {go r.2}"
    s!"match ({args inputs}) \{ {", ".intercalate (rows.map row)} }"
  | .call f es => s!"{if f = follow then "follow" else "join"}({args es})"

/-! ## Generating -/

structure Gen where
  program : Program := {}
  random : UInt64
  /-- Closed expressions to use again: branches narrow an expression wherever it
  occurs, so programs have to repeat them. -/
  pool : Array (Nat × ExprId) := #[]

abbrev G := StateM Gen

def roll (n : Nat) : G Nat := modifyGet fun g =>
  let r : UInt64 := g.random * 6364136223846793005 + 1442695040888963407
  let x := (r >>> 33).toNat
  (x % n, { g with random := r })

def oneOf [Inhabited α] (xs : List α) : G α := do return xs[← roll xs.length]!

def either (x y : G α) : G α := do if (← roll 2) = 0 then x else y

def isClosed (p : Program) (n : Node) : Bool :=
  -- Free variables, looked up in what was already interned.
  let rec free (fuel : Nat) (n : Node) : List Nat :=
    match fuel with
    | 0 => []
    | fuel + 1 =>
      let sub (e : ExprId) := free fuel p.nodes[e]!
      let all (es : List ExprId) := es.flatMap sub
      match n with
      | .lit _ => []
      | .var x => [x]
      | .alias e | .binding _ e | .index e _ | .read _ e => sub e
      | .tuple es | .list es | .strict _ es | .inspect _ es | .call _ es => all es
      | .choose b y z => all [b, y, z]
      | .find xs x b | .every xs x b | .map xs x b | .filter xs x b =>
        sub xs ++ (sub b).filter (· ≠ x)
      | .select inputs rows => all inputs ++ rows.flatMap fun r => all (r.1.filterMap id ++ [r.2])
  (free 60 n).isEmpty

/-- Equal expressions share one number, as in the compiled image. -/
def node (n : Node) : G ExprId := modifyGet fun g =>
  match g.program.nodes.idxOf? n with
  | some i => (i, g)
  | none =>
    let p := g.program
    (p.nodes.size, { g with program :=
      { p with nodes := p.nodes.push n, closed := p.closed.push (isClosed p n) } })

def word (s : String) : G ExprId := node (.lit (.atom (.text s)))
def boolean (b : Bool) : G ExprId := node (.lit (.atom (.bool b)))
def strict (op : Op) (es : List ExprId) : G ExprId := node (.strict op.number es)
def inspect (op : Op) (es : List ExprId) : G ExprId := node (.inspect op.number es)

inductive Ty where
  | text | bool | list | alts
  deriving DecidableEq, Repr, Inhabited

def Ty.code : Ty → Nat | .text => 0 | .bool => 1 | .list => 2 | .alts => 3

def names : List String := ["a", "b", "c"]

mutual
partial def key (ty : Ty) (n vars : Nat) : G ExprId := do
  let part ← if (← roll 3) = 0 && n > 0 then expr .text (n - 1) vars else word (← oneOf names)
  match ty with
  | .text => if (← roll 3) = 0 then node (.tuple [part, ← word "slot"]) else return part
  | .bool => node (.tuple [← word "flag", part])
  | .list => node (.tuple [← word "list", part])
  | .alts => node (.tuple [← word "alts", part])

partial def assumption (n vars : Nat) : G ExprId := do
  let ty ← oneOf [Ty.text, .text, .bool, .list, .alts]
  node (.tuple [← key ty 0 vars, ← expr ty (n - 1) vars])

partial def hypothesis (op : Op) (ty : Ty) (n vars : Nat) : G ExprId := do
  let k ← key ty (n - 1) vars
  let first ← assumption n vars
  let as ← if (← roll 3) = 0 then pure [first, ← assumption n vars] else pure [first]
  strict op [k, ← node (.list as)]

/-- A match on one or two selectors that always ends with a wildcard. -/
partial def rowsFor (count : Nat) : G (List (List (List (Option ExprId)))) := do
  let mut cases := []
  let shuffled := if (← roll 2) = 0 then names else names.reverse
  for name in shuffled.take (1 + (← roll 2)) do
    let first ← word name
    if count = 1 then cases := cases ++ [[[some first]]]
    else
      let second ← word (← oneOf names)
      cases := cases ++ [[[some first, some second]] ++ (if (← roll 2) = 0 then [[none, some first]] else [])]
  return cases ++ [[List.replicate count none]]

partial def select (scrutinee ty : Ty) (n vars : Nat) : G ExprId := do
  let count := 1 + (← roll 4) / 3
  let mut inputs := []
  for i in List.range count do
    inputs := inputs ++ [← expr (if i = 0 then scrutinee else .text) (n - 1) vars]
  let mut rows : List Row := []
  for alternatives in ← rowsFor count do
    let value ← expr ty (n - 1) vars
    rows := rows ++ alternatives.map (·, value)
  node (.select inputs rows)

partial def fresh (ty : Ty) (n vars : Nat) : G ExprId := do
  if ty = .text && vars > 0 && (← roll (2 + n)) < 2 then return ← node (.var (← roll vars))
  if n = 0 then
    let get (kind : Read) (ty : Ty) := do node (.read kind (← key ty 0 vars))
    match ty with
    | .text => return ← either (do word (← oneOf names)) (get .get .text)
    | .bool => return ← either (do boolean ((← roll 2) = 0)) (get .get .bool)
    | .list => return ← either (do node (.list [← word (← oneOf names)])) (get .getAll .text)
    | .alts => return ← get .get .alts
  let sub (ty : Ty) := expr ty (n - 1) vars
  let inner (ty : Ty) := expr ty (n - 1) (vars + 1)
  let get (kind : Read) (ty : Ty) := do node (.read kind (← key ty n vars))
  match ty with
  | .text =>
    match ← roll 24 with
    | 0 | 1 | 2 | 3 | 4 | 5 => get .get .text
    | 6 => get .earlier .text
    | 7 | 8 => strict .first [← sub .list]
    | 9 => strict .last [← sub .list]
    | 10 => node (.index (← sub .list) (← roll 2))
    | 11 | 12 | 13 => node (.find (← sub .list) vars (← inner .text))
    | 14 => node (.choose (← sub .bool) (← sub .text) (← sub .text))
    | 15 | 16 | 17 => select .text .text n vars
    | 18 => node (.index (← node (.tuple [← sub .text, ← sub .text])) (← roll 2))
    | 19 => strict .concat [← node (.list [← sub .text, ← sub .text])]
    | 20 | 21 => hypothesis .hypothetical .text n vars
    | 22 => node (.call follow [← sub .text, ← sub .list])
    | _ => node (.call join [← sub .list])
  | .bool =>
    match ← roll 13 with
    | 0 | 1 | 2 => get .get .bool
    | 3 | 4 => inspect .equal [← sub .text, ← sub .text]
    | 5 | 6 => inspect .isPresent [← sub .text]
    | 7 | 8 => strict .not [← inspect .isPresent [← sub .text]]
    | 9 => strict .hasMultiple [← sub .list]
    | 10 | 11 => node (.every (← sub .list) vars (← inner .bool))
    | _ => strict .contains [← sub .list, ← sub .text]
  | .list =>
    match ← roll 16 with
    | 0 | 1 | 2 => get .getAll .text
    | 3 => get .facts .text
    | 4 => get .get .list
    | 5 | 6 => node (.list [← sub .text, ← sub .text])
    | 7 | 8 => node (.map (← sub .list) vars (← inner .text))
    | 9 | 10 => node (.filter (← sub .list) vars (← inner .bool))
    | 11 | 12 => inspect .values [← sub .alts]
    | 13 => strict .tail [← sub .list]
    | 14 => strict .unique [← sub .list]
    | _ => hypothesis .hypotheticalAll .text n vars
  | .alts =>
    match ← roll 5 with
    | 0 | 1 => get .get .alts
    | 2 | 3 => strict .alternatives [← sub .list]
    | _ => select .alts .text n vars

partial def expr (ty : Ty) (n vars : Nat) : G ExprId := do
  let known := (← get).pool.filter (·.1 = ty.code)
  if known.size > 0 && (← roll 4) = 0 then return (known[← roll known.size]!).2
  let e ← fresh ty n vars
  modify fun g => if g.program.closed[e]! then { g with pool := g.pool.push (ty.code, e) } else g
  return e
end

def write (guards : List Guard) (n : Nat) : G Unit := do
  let ty ← oneOf [Ty.text, .text, .text, .bool, .list, .alts]
  let many := ty = .text && (← roll 4) = 0
  let k ← key ty n 0
  let v ← expr (if many then .list else ty) n 0
  modify fun g =>
    let p := g.program
    { g with program := { p with
      rules := p.rules.push ⟨p.rules.size, guards, k, v, many⟩
      source := p.source ++
        s!"{if many then "contributeAll" else "contribute"}({render p k}, {render p v})\n" } }

def emit (s : String) : G Unit := modify fun g =>
  { g with program := { g.program with source := g.program.source ++ s } }

partial def action (guards : List Guard) (n : Nat) : G Unit := do
  let kind ← roll 10
  if guards.length ≥ 2 || kind < 5 then write guards n
  else if kind < 7 then
    let c ← expr .bool n 0
    emit s!"when {render (← get).program c} \{\n"
    action (guards ++ [.cond c true]) n
    emit "}"
    if (← roll 2) = 0 then
      emit " else {\n"
      action (guards ++ [.cond c false]) n
      emit "}"
    emit "\n"
  else
    let count := 1 + (← roll 4) / 3
    let mut inputs := []
    for _ in List.range count do
      inputs := inputs ++ [← expr (← oneOf [Ty.text, .alts, .alts]) n 0]
    let cases ← rowsFor count
    let rows : List Row := cases.zipIdx.flatMap fun (alternatives, i) => alternatives.map (·, i)
    let p := (← get).program
    emit s!"match ({", ".intercalate (inputs.map (render p))}) \{\n"
    for (alternatives, i) in cases.zipIdx do
      let row (r : List (Option ExprId)) :=
        ", ".intercalate (r.map fun | none => "_" | some e => render p e)
      emit s!"{" | ".intercalate (alternatives.map row)} => \{\n"
      if i + 1 < cases.length || (← roll 2) = 0 then action (guards ++ [.case inputs rows i]) n
      emit "}\n"
    emit "}\n"

/-- The recursive operations every program may call. -/
def functions : G (Nat → ExprId) := do
  let no ← boolean false
  let yes ← boolean true
  let more (list : ExprId) := do inspect .isPresent [← node (.index list 0)]
  let start ← node (.var startParam)
  let steps ← node (.var stepsParam)
  let slot ← node (.read .get (← node (.tuple [start, ← word "slot"])))
  let next ← node (.call follow [slot, ← strict .tail [steps]])
  let followed ← node (.select [← more steps] [([some no], start), ([some yes], next)])
  let parts ← node (.var partsParam)
  let rest ← node (.call join [← strict .tail [parts]])
  let joined ← strict .concat [← node (.list [← node (.index parts 0), rest])]
  let whole ← node (.select [← more parts] [([some no], ← word ""), ([some yes], joined)])
  return fun f => if f = follow then followed else whole

def program (seed : Nat) : (Nat → ExprId) × Program :=
  let make : G (Nat → ExprId) := do
    let bodies ← functions
    let size ← roll 5
    let n := 1 + (← roll 3)
    for _ in List.range (3 + size) do action [] n
    return bodies
  let (bodies, g) := make.run { random := (UInt64.ofNat seed + 1) * 11400714819323198485 }
  (bodies, g.program)

/-! ## Expected results -/

def Leaf.show : Leaf → List String
  | .waiting => []
  | .wrote k vs => vs.map fun v => k.value.show ++ " = " ++ v.show

def expected (E : Engine) (T : Store) (q : Nat) : String × List String :=
  let st := T.state q
  let failed : Bool := match E.rules[q]? with
    | some rule => decide (E.outcome T rule = .error)
    | none => false
  let state := if failed then "failed" else if Leaf.waiting ∈ st.leaves then "waiting"
    else if st.leaves.isEmpty then "absent" else "present"
  (state, (st.leaves.flatMap Leaf.show).eraseDups)

def asks : Node → Bool
  | .strict f _ => f = Op.hypothetical.number || f = Op.hypotheticalAll.number
  | _ => false

def results (seed nesting : Nat) : Option (Program × List (String × List String)) := do
  let (bodies, p) := program seed
  -- Each one settles the whole program again, in every round.
  guard (p.nodes.countP asks ≤ 2)
  let judge (undecided : Res Value) := do
    let E := engine p bodies undecided nesting []
    let T ← run E limit .start
    return E.ids.map (expected E T)
  let answer ← judge .error
  guard ([.blocked, .val (.atom (.text "undecided")) false].all (judge · = some answer))
  return (p, answer)

def escape (s : String) : String :=
  s.foldl (fun out c => out ++
    (if c = '"' then "\\\"" else if c = '\\' then "\\\\" else if c = '\n' then "\\n" else c.toString)) ""

def json (seed : Nat) (p : Program) (rules : List (String × List String)) : String :=
  let string (s : String) := quote (escape s)
  let rule (r : String × List String) :=
    s!"[{string r.1}, [{", ".intercalate (r.2.map string)}]]"
  s!"\{\"seed\": {seed}, \"actions\": {string p.source}, \"rules\": [{", ".intercalate (rules.map rule)}]}"

end YL

open YL in
def main (args : List String) : IO Unit := do
  let seed := (args[0]? >>= String.toNat?).getD 0
  let count := (args[1]? >>= String.toNat?).getD 100
  let nesting := (args[2]? >>= String.toNat?).getD 1
  if args[2]? = some "source" then IO.println (program seed).2.source
  else for seed in List.range' seed count do
    if let some (p, rules) := results seed nesting then IO.println (json seed p rules)
