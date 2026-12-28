import YL.Eval
import YL.Pattern

/-!
# Rules, the store and footprints

One `Rule` is a `Producer` of the engine: a `contribute` or `contributeAll` with
the conditions and matches around it, already attached to one syntax occurrence.
Diagnostics are left out; they read the store like values do.

`evalRule` mirrors `evaluate_producer`, `look` mirrors `lookup_visible`,
`branches` mirrors `possible_branches`, and `absExpr` mirrors `abstract_expr`.
-/

namespace YL
open Res

inductive Guard where
  | cond (condition : ExprId) (expected : Bool)
  | case (inputs : List ExprId) (rows : List Row) (selected : Nat)
  deriving Repr, Inhabited

structure Rule where
  order : Nat
  guards : List Guard
  key : ExprId
  value : ExprId
  /-- `contributeAll`: the value lists the contributions. -/
  many : Bool
  deriving Repr, Inhabited

/-- What one branch of a rule has written. -/
inductive Leaf where
  | waiting
  | wrote (key : Key) (values : List Value)
  deriving Repr, DecidableEq

structure State where
  leaves : List Leaf
  approx : Bool
  deriving Repr, DecidableEq

/-- No later round changes a settled rule (`Later.settled` and `evalRule_stable`). -/
def State.Settled (st : State) : Prop := st.approx = false ∧ Leaf.waiting ∉ st.leaves

instance (st : State) : Decidable st.Settled := inferInstanceAs (Decidable (_ ∧ _))

structure Store where
  state : Nat → State
  print : Nat → Pat

structure Engine where
  lang : Lang
  rules : List Rule
  /-- Assumptions of the hypothetical query this engine answers, if any. -/
  assumed : List (Key × Value)
  fuel : Nat
  depth : Nat

/-! ## Reading -/

def Leaf.valuesAt (k : Key) : Leaf → List Value
  | .waiting => []
  | .wrote key values => if key = k then values else []

/-- The values one rule contributes to a key; repeating one adds nothing. -/
def State.valuesAt (st : State) (k : Key) : List Value :=
  dedupe (st.leaves.flatMap (Leaf.valuesAt k))

/-- What an assumption contributes when all values are read. -/
def Value.contributions : Value → List Value
  | .absent => []
  | .alts vs => vs
  | v => [v]

def visible (o : Option Nat) (rule : Rule) : Bool :=
  match o with
  | some o => decide (rule.order < o)
  | none => false

namespace Engine
variable (E : Engine)

def ids : List Nat := List.range E.rules.length

/-- The rules that may write a key, as far as their footprints tell. -/
def writers (s : Store) (m : Read) (o : Option Nat) (k : Key) : List Nat :=
  E.ids.filter fun p =>
    (s.print p).accepts k && (m != .earlier || ((E.rules[p]?).map (visible o)).getD false)

def look (s : Store) : Look := fun m o k =>
  if m = .earlier ∧ o = none then .blocked
  else match E.assumed.lookup k with
    | some v =>
      if m = .get ∨ m = .earlier then .val v false
      else .val (.list v.contributions) (decide (m = .facts))
    | none =>
      let found := (E.writers s m o k).flatMap fun p => (s.state p).valuesAt k
      if m = .facts then .val (.list (dedupe found)) true
      else if (E.writers s m o k).all fun p => decide (Leaf.waiting ∉ (s.state p).leaves) then
        let approx := (E.writers s m o k).any fun p => (s.state p).approx
        if m = .getAll then .val (.list found) approx
        else match found with
          | [] => .val .absent approx
          | [v] => .val v approx
          -- Two different contributions conflict; the reader waits and is reported.
          | _ => .blocked
      else .blocked

end Engine

/-! ## Evaluating a rule -/

/-- A branch of a rule. It is `waiting` when a condition around it is unsettled. -/
structure Path where
  branch : Branch
  waiting : Bool

abbrev Ev := Branch → ExprId → Res Value

/-- All combinations of selector members. A blocked selector stays open and the
others still narrow the branch. -/
def split (ev : Ev) : List ExprId → Branch → Res (List (List (Option Value) × Branch))
  | [], b => .val [([], b)] false
  | i :: is, b =>
    match ev b i with
    | .error => .error
    | .blocked => (split ev is ((i, none) :: b)).map (List.map fun r => (none :: r.1, r.2))
    | .val v f => ((Res.seq (v.members.map fun m =>
        (split ev is ((i, some m) :: b)).map
          (List.map fun r => (some m :: r.1, r.2)))).map List.flatten).mark f

def allSome : List (Option Value) → Option (List Value)
  | [] => some []
  | none :: _ => none
  | some v :: vs => (allSome vs).map (v :: ·)

def caseStep (ev : Ev) (rows : List Row) (selected : Nat) (waiting : Bool)
    (combo : List (Option Value) × Branch) : Res (List Path) :=
  match allSome combo.1 with
  | none => .val [⟨combo.2, true⟩] false
  | some values =>
    match pick (ev combo.2) values rows with
    | .error => .error
    | .blocked => .val [⟨combo.2, true⟩] false
    | .val target f =>
      if target = some selected then .val [⟨combo.2, waiting⟩] f else .val [] (f || waiting)

def guardStep (ev : Ev) : Guard → Path → Res (List Path)
  | .cond e expected, r =>
    match ev r.branch e with
    | .error => .error
    | .blocked => .val [⟨r.branch, true⟩] false
    | .val (.atom (.bool x)) f =>
      if x = expected then .val [r] f else .val [] (f || r.waiting)
    | .val .absent f => .val [] (f || r.waiting)
    | .val _ _ => .error
  | .case inputs rows selected, r =>
    (split ev inputs r.branch).bind fun combos =>
      (Res.seq (combos.map (caseStep ev rows selected r.waiting))).map List.flatten

def runGuards (ev : Ev) : List Guard → List Path → Res (List Path)
  | [], rs => .val rs false
  | g :: gs, rs => (Res.seq (rs.map (guardStep ev g))).bind fun rss => runGuards ev gs rss.flatten

/-- A value that contributes nothing, whatever its key becomes. -/
def contributesNothing (many : Bool) (v : Value) : Bool :=
  v = .absent || (many && v = .list [])

def written (many : Bool) (k : Key) (v : Value) : Res (Option Leaf) :=
  match many, v with
  | _, .absent => .val none false
  | false, v => .val (some (.wrote k [v])) false
  | true, .list vs => .val (some (.wrote k (dedupe (vs.filter (· ≠ .absent))))) false
  | true, _ => .error

def leafOf (evKey ev : Ev) (rule : Rule) (r : Path) : Res (Option Leaf) :=
  if r.waiting then .val (some .waiting) false
  else match evKey r.branch rule.key with
    | .error => .error
    | .blocked =>
      match ev r.branch rule.value with
      | .error => .error
      | .blocked => .val (some .waiting) false
      | .val v _ =>
        if contributesNothing rule.many v then .val none true else .val (some .waiting) false
    | .val key f =>
      match key.address with
      | .invalid => .error
      | .absent => .val none f
      | .key k =>
        match ev r.branch rule.value with
        | .error => .error
        | .blocked => .val (some .waiting) f
        | .val v f' => (written rule.many k v).mark (f || f')

namespace Engine
variable (E : Engine)

def evAt (s : Store) (rule : Rule) : Ev := fun b e =>
  eval E.lang (E.look s) E.fuel ⟨some rule.order, b⟩ [] e

def evKeyAt (s : Store) (rule : Rule) : Ev := fun b e =>
  evalKey E.lang.node (fun e => (entry b e).isSome) (E.evAt s rule b) E.fuel e

def outcome (s : Store) (rule : Rule) : Res (List (Option Leaf)) :=
  (runGuards (E.evAt s rule) rule.guards [⟨[], false⟩]).bind fun rs =>
    Res.seq (rs.map (leafOf (E.evKeyAt s rule) (E.evAt s rule) rule))

/-- One evaluation of a rule. A failure is reported and may be gone next round. -/
def evalRule (s : Store) (p : Nat) : State :=
  match E.rules[p]? with
  | none => ⟨[], false⟩
  | some rule =>
    match E.outcome s rule with
    | .val leaves f => ⟨leaves.filterMap id, f⟩
    | _ => ⟨[], true⟩

end Engine

/-! ## Footprints -/

/-- The value an expression has now and in every later round, if known. -/
def Res.settled : Res Value → Option Value
  | .val v false => some v
  | _ => none

theorem Res.settled_eq {r : Res Value} {v : Value} : r.settled = some v ↔ r = .val v false := by
  rcases r with ⟨w, f⟩ | _ | _ <;> simp [settled]
  cases f <;> simp

abbrev Known := Branch → ExprId → Option Value

def splitKnown (known : Known) : List ExprId → Branch → List (List (Option Value) × Branch)
  | [], b => [([], b)]
  | i :: is, b =>
    match known b i with
    | some v => v.members.flatMap fun m =>
      (splitKnown known is ((i, some m) :: b)).map fun r => (some m :: r.1, r.2)
    | none => (splitKnown known is ((i, none) :: b)).map fun r => (none :: r.1, r.2)

inductive Verdict where
  | no | maybe | sure
  deriving DecidableEq, Repr

def Verdict.and : Verdict → Verdict → Verdict
  | .no, _ => .no
  | _, .no => .no
  | .sure, .sure => .sure
  | _, _ => .maybe

def rowVerdict (known : ExprId → Option Value) : List (Option ExprId) → List (Option Value) → Verdict
  | [], [] => .sure
  | none :: ps, _ :: vs => rowVerdict known ps vs
  | some p :: ps, v :: vs =>
    (match known p, v with
      | some w, some v => if w = v then Verdict.sure else .no
      | _, _ => .maybe).and (rowVerdict known ps vs)
  | _, _ => .no

/-- `can_select`: whether a match can still select this case. -/
def canPick (known : ExprId → Option Value) (selected : Nat) (values : List (Option Value)) :
    List Row → Bool
  | [] => false
  | (row, target) :: rest =>
    match rowVerdict known row values with
    | .no => canPick known selected values rest
    | .sure => decide (target = selected)
    | .maybe => decide (target = selected) || canPick known selected values rest

def branchStep (known : Known) : Guard → Branch → List Branch
  | .cond e expected, b =>
    match known b e with
    | some (.atom (.bool x)) => if x = expected then [b] else []
    | some .absent => []
    | _ => [b]
  | .case inputs rows selected, b =>
    ((splitKnown known inputs b).filter fun r => canPick (known r.2) selected r.1 rows).map (·.2)

def runBranches (known : Known) : List Guard → List Branch → List Branch
  | [], bs => bs
  | g :: gs, bs => runBranches known gs (bs.flatMap (branchStep known g))

def Guard.isCase : Guard → Bool
  | .case .. => true
  | .cond .. => false

namespace Engine
variable (E : Engine)

/-- `settled_value`. Order-dependent reads count as unknown here. -/
def known (s : Store) (l : Locals) : Known := fun b e =>
  (eval E.lang (E.look s) E.fuel ⟨none, b⟩ l e).settled

/-- The branches in which a rule can still act. -/
def branches (s : Store) (rule : Rule) : List Branch :=
  if rule.guards.any Guard.isCase then runBranches (E.known s []) rule.guards [[]] else [[]]

def leafPats (key : Pat) : Leaf → List (Unit → Pat)
  | .waiting => []
  | .wrote k vs => if key.accepts k then vs.map fun v _ => Pat.ofValue v else []

/-- `abstract_contributions`: every value `get` can still return for these keys. -/
def readPat (s : Store) (value : Branch → ExprId → Pat) (key : Pat) : Pat :=
  .unite
    ((E.assumed.filterMap fun a =>
        if key.accepts a.1 then some (fun _ : Unit => Pat.ofValue a.2) else none) ++
      E.ids.flatMap fun p =>
        match E.rules[p]? with
        | none => []
        | some rule =>
          if key.overlaps (s.print p) then
            (s.state p).leaves.flatMap (leafPats key) ++
              (if (s.state p).Settled then []
              else if rule.many then [fun _ => .any]
              else (E.branches s rule).map fun b _ => value b rule.value)
          else [])

/-- `abstract_expr`: every value an expression can still have, now or later. -/
def absExpr (s : Store) : Nat → Branch → Locals → ExprId → Pat
  | 0, _, _, _ => .any
  | d + 1, b, l, e =>
    match entry b e with
    | some none => .any
    | narrowed =>
      match E.known s l b e with
      | some v => Pat.ofValue v
      | none =>
        match narrowed, E.lang.node e with
        | some _, _ => .any
        | none, .alias e => absExpr s d b l e
        | none, .binding _ e => absExpr s d b l e
        | none, .tuple es => .tuple (es.map (absExpr s d b l))
        | none, .index e i =>
          match E.lang.node e, (entry b e).isSome with
          | .tuple es, false => ((es[i]?).map (absExpr s d b l)).getD .empty
          | .list es, false => ((es[i]?).map (absExpr s d b l)).getD .empty
          | _, _ => (absExpr s d b l e).atIndex i
        | none, .read .get k => E.readPat s (fun b e => absExpr s d b [] e) (absExpr s d b l k)
        | none, .find xs x body =>
          match E.known s l b xs with
          | some (.list vs) => .unite (vs.map fun v _ => absExpr s d b ((x, v) :: l) body)
          | _ => .any
        | none, _ => .any

/-- The keys a rule can still write. -/
def footprint (s : Store) (p : Nat) : Pat :=
  match E.rules[p]? with
  | none => .empty
  | some rule => .unite ((E.branches s rule).map fun b _ => E.absExpr s E.depth b [] rule.key)

end Engine
end YL
