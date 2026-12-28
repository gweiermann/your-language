import YL.Value

/-!
# Evaluating expressions against a store

`eval` mirrors `Engine::eval_inner` and `Engine::call`. Expressions live in an
arena and refer to each other by number, as in the compiled image, because a
match narrows an expression *by its number* inside a branch.

The store is a parameter (`Look`): evaluation only ever asks it for keys. Fuel
stands for the engine's nesting limit, and running out of it is an error there
too.
-/

namespace YL

/-- The outcome of an evaluation. `approx` marks a value that a later round may
still change although nothing in it is pending (`Trace::approximate`). -/
inductive Res (α : Type) where
  | val (value : α) (approx : Bool)
  | blocked
  | error
  deriving Repr, DecidableEq

namespace Res
variable {α β : Type}

def mark (flag : Bool) : Res α → Res α
  | val a f => val a (flag || f)
  | blocked => blocked
  | error => error

def bind : Res α → (α → Res β) → Res β
  | val a f, g => (g a).mark f
  | blocked, _ => blocked
  | error, _ => error

def map (g : α → β) (r : Res α) : Res β := r.bind fun a => val (g a) false

/-- Left to right; the first blocked or failing element decides. -/
def seq : List (Res α) → Res (List α)
  | [] => val [] false
  | r :: rs => r.bind fun a => (seq rs).map (a :: ·)

/-- Settled for good: a value no later round changes. -/
def Final (r : Res α) : Prop := ∃ a, r = val a false

/-- What a relation between two evaluations preserves: final results only, or
(for more fuel and the same store) everything that is not an error. -/
def Good (final : Bool) (r : Res α) : Prop :=
  match final with
  | true => ∃ a, r = val a false
  | false => r ≠ error

def Keeps (final : Bool) (r r' : Res α) : Prop := Good final r → r' = r

theorem Keeps.refl (b : Bool) (r : Res α) : Keeps b r r := fun _ => rfl

theorem good_mark {b f : Bool} {r : Res α} (h : Good b (r.mark f)) : Good b r := by
  cases b <;> cases r <;> simp_all [Good, mark]

theorem good_bind {b : Bool} {r : Res α} {g : α → Res β} (h : Good b (r.bind g)) :
    Good b r ∧ ∀ a f, r = val a f → Good b (g a) := by
  cases r with
  | val a f =>
    refine ⟨?_, ?_⟩
    · cases b
      · simp [Good]
      · obtain ⟨c, hc⟩ := h
        simp only [bind] at hc
        cases hg : g a <;> simp [hg, mark] at hc
        exact ⟨a, by simp [hc.2.1]⟩
    · rintro a' f' h'; simp at h'; obtain ⟨rfl, rfl⟩ := h'
      exact good_mark (by simpa [bind] using h)
  | blocked => exact ⟨by cases b <;> simp_all [Good, bind], by simp⟩
  | error => exact ⟨by cases b <;> simp_all [Good, bind], by simp⟩

theorem Keeps.bind {b : Bool} {r r' : Res α} {g g' : α → Res β}
    (h : Keeps b r r') (hg : ∀ a, Keeps b (g a) (g' a)) : Keeps b (r.bind g) (r'.bind g') := by
  intro hgood
  obtain ⟨h1, h2⟩ := good_bind hgood
  rw [h h1]
  cases r with
  | val a f => simp only [Res.bind]; rw [hg a (h2 a f rfl)]
  | blocked => rfl
  | error => rfl

theorem Keeps.map {b : Bool} {r r' : Res α} {g : α → β} (h : Keeps b r r') :
    Keeps b (r.map g) (r'.map g) := h.bind fun _ => Keeps.refl _ _

theorem Keeps.seq {b : Bool} {ι : Type} {f f' : ι → Res α} : ∀ {is : List ι},
    (∀ i ∈ is, Keeps b (f i) (f' i)) → Keeps b (Res.seq (is.map f)) (Res.seq (is.map f'))
  | [], _ => Keeps.refl _ _
  | i :: is, h => by
    simp only [List.map_cons, Res.seq]
    exact (h i (by simp)).bind fun _ => (Keeps.seq fun j hj => h j (by simp [hj])).map

theorem mark_val {f : Bool} {r : Res α} {a : α} {g : Bool} :
    r.mark f = val a g ↔ ∃ f', r = val a f' ∧ g = (f || f') := by
  cases r with
  | val a' f' =>
    simp only [mark, val.injEq]
    constructor
    · rintro ⟨rfl, rfl⟩; exact ⟨f', ⟨rfl, rfl⟩, rfl⟩
    · rintro ⟨_, ⟨rfl, rfl⟩, rfl⟩; exact ⟨rfl, rfl⟩
  | blocked => simp [mark]
  | error => simp [mark]

theorem bind_val {r : Res α} {g : α → Res β} {b : β} {f : Bool} :
    r.bind g = val b f ↔ ∃ a f₁ f₂, r = val a f₁ ∧ g a = val b f₂ ∧ f = (f₁ || f₂) := by
  cases r with
  | val a f₁ =>
    simp only [bind, mark_val]
    constructor
    · rintro ⟨f', h, rfl⟩; exact ⟨a, f₁, f', rfl, h, rfl⟩
    · rintro ⟨a', f₁', f₂, h, h', rfl⟩; simp at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨f₂, h', rfl⟩
  | blocked => simp [bind]
  | error => simp [bind]

theorem map_val {r : Res α} {g : α → β} {b : β} {f : Bool} :
    r.map g = val b f ↔ ∃ a, r = val a f ∧ g a = b := by
  simp only [map, bind_val]
  constructor
  · rintro ⟨a, f₁, f₂, h, h', rfl⟩; simp at h'; obtain ⟨rfl, rfl⟩ := h'; exact ⟨a, by simp [h], rfl⟩
  · rintro ⟨a, h, rfl⟩; exact ⟨a, f, false, h, rfl, by simp⟩

/-- A sequence has a value exactly when every element has one. -/
theorem seq_val {ι : Type} {f : ι → Res α} : ∀ {is : List ι} {as : List α} {g : Bool},
    Res.seq (is.map f) = val as g →
      as.length = is.length ∧
        ∀ i (hi : i < is.length) (ha : i < as.length), ∃ f', f is[i] = val as[i] f'
  | [], as, g, h => by simp [Res.seq] at h; simp [← h.1]
  | j :: js, as, g, h => by
    simp only [List.map_cons, Res.seq, bind_val, map_val] at h
    obtain ⟨a, f₁, f₂, ha, ⟨rest, hr, rfl⟩, rfl⟩ := h
    obtain ⟨hl, hs⟩ := seq_val hr
    refine ⟨by simp [hl], ?_⟩
    intro i hi ha'
    cases i with
    | zero => exact ⟨f₁, by simpa using ha⟩
    | succ i => simpa using hs i (by simpa using hi) (by simpa using ha')

end Res

/-! ## Programs -/

abbrev ExprId := Nat

inductive Read where
  | get | getAll | facts | earlier
  deriving DecidableEq, Repr

/-- One alternative of a match case with the case it belongs to: the expression
of a value match, the position of an action match. `none` is a wildcard. -/
abbrev Row := List (Option ExprId) × Nat

inductive Node where
  | lit (value : Value)
  | var (name : Nat)
  /-- `Block`: its value is that of the inner expression. -/
  | alias (inner : ExprId)
  /-- `BindingValue`: reads keep the position of the defining rule group. -/
  | binding (order : Nat) (inner : ExprId)
  | tuple (items : List ExprId)
  | list (items : List ExprId)
  | index (value : ExprId) (position : Nat)
  | read (kind : Read) (key : ExprId)
  /-- An operation that is absent as soon as one argument is. -/
  | strict (op : Nat) (args : List ExprId)
  /-- `isPresent`, `equal`, `isList` and `values` inspect absent arguments. -/
  | inspect (op : Nat) (args : List ExprId)
  | choose (condition yes no : ExprId)
  | find (items : ExprId) (name : Nat) (body : ExprId)
  | every (items : ExprId) (name : Nat) (body : ExprId)
  | map (items : ExprId) (name : Nat) (body : ExprId)
  | filter (items : ExprId) (name : Nat) (body : ExprId)
  | select (inputs : List ExprId) (rows : List Row)
  | call (function : Nat) (args : List ExprId)
  deriving Repr, Inhabited

/-- The static part of a compiled language, and its pure operations. A
hypothetical query is such an operation: it starts from the program and its
arguments and never sees the store of its caller. -/
structure Lang where
  node : ExprId → Node
  params : Nat → List Nat
  body : Nat → ExprId
  /-- Expressions without free parameters keep their narrowing inside a call. -/
  closed : ExprId → Bool
  op : Nat → List Value → Res Value

/-- The branch an evaluation is in. `none` marks a selector that is unsettled. -/
abbrev Branch := List (ExprId × Option Value)

structure Ctx where
  order : Option Nat
  branch : Branch

abbrev Locals := List (Nat × Value)
abbrev Look := Read → Option Nat → Key → Res Value

def Ctx.extend (c : Ctx) (selected : Branch) : Ctx := { c with branch := selected ++ c.branch }

/-- The members a selector value is distributed over. -/
def Value.members : Value → List Value
  | .alts (v :: vs) => v :: vs
  | v => [v]

def Value.isAlts : Value → Bool
  | .alts (_ :: _) => true
  | _ => false

/-! ## Evaluation -/

/-- Arguments of a strict operation; `none` when one of them is absent. An
absence found behind a blocked argument is right, but not yet final. -/
def strictArgs : List (Res Value) → Bool → Res (Option (List Value))
  | [], waiting => if waiting then .blocked else .val (some []) false
  | .val .absent f :: _, waiting => .val none (f || waiting)
  | .val v f :: rs, waiting => ((strictArgs rs waiting).map (Option.map (v :: ·))).mark f
  | .blocked :: rs, _ => strictArgs rs true
  | .error :: _, _ => .error

/-- The parts of a tuple key; absent as soon as one part is. -/
def keyParts : List (Res Value) → Bool → Res (Option (List Value))
  | [], waiting => if waiting then .blocked else .val (some []) false
  | .val v f :: rs, waiting =>
    match v.address with
    | .absent => .val none (f || waiting)
    | .invalid => .error
    | .key _ => ((keyParts rs waiting).map (Option.map (v :: ·))).mark f
  | .blocked :: rs, _ => keyParts rs true
  | .error :: _, _ => .error

def tupleOrAbsent : Option (List Value) → Value
  | none => .absent
  | some vs => .tuple vs

/-- `eval_key`. `narrowed` tells whether a branch already fixes the expression. -/
def evalKey (node : ExprId → Node) (narrowed : ExprId → Bool) (ev : ExprId → Res Value) :
    Nat → ExprId → Res Value
  | 0, _ => .error
  | d + 1, e =>
    match node e, narrowed e with
    | .tuple parts, false =>
      (keyParts (parts.map (evalKey node narrowed ev d)) false).map tupleOrAbsent
    | _, _ => ev e

def findLoop (f : Value → Res Value) : List Value → Res Value
  | [] => .val .absent false
  | v :: vs => (f v).bind fun r => if r = .absent then findLoop f vs else .val r false

/-- Stops at the first element that decides, and waits for a pending one before
looking at the next: a later element must not decide first. -/
def everyLoop (f : Value → Res Value) : List Value → Res Value
  | [] => .val (.atom (.bool true)) false
  | v :: vs => (f v).bind fun r =>
    match r with
    | .atom (.bool true) => everyLoop f vs
    | .atom (.bool false) => .val r false
    | .absent => .val .absent false
    | _ => .error

def keepIf (f : Value → Res Value) (v : Value) : Res (List Value) :=
  (f v).bind fun r =>
    match r with
    | .atom (.bool true) => .val [v] false
    | .atom (.bool false) => .val [] false
    | .absent => .val [] false
    | _ => .error

def dedupe : List Value → List Value
  | [] => []
  | v :: vs => v :: (dedupe vs).filter (· ≠ v)

/-- One combination of selector members, and what its branch adds. -/
structure Combo where
  values : List Value
  selected : Branch
  distributed : Bool

/-- Every combination of the members of all selectors, each in its own branch. -/
def distribute (ev : Ctx → ExprId → Res Value) : List ExprId → Ctx → Res (List Combo)
  | [], _ => .val [⟨[], [], false⟩] false
  | i :: is, c => (ev c i).bind fun v =>
    let narrowed := fun m => if v.isAlts then [(i, some m)] else []
    (Res.seq (v.members.map fun m =>
      (distribute ev is (c.extend (narrowed m))).map (List.map fun r =>
        ⟨m :: r.values, r.selected ++ narrowed m, v.isAlts || r.distributed⟩))).map List.flatten

def rowMatches (ev : ExprId → Res Value) : List (Option ExprId) → List Value → Res Bool
  | [], [] => .val true false
  | none :: ps, _ :: vs => rowMatches ev ps vs
  | some p :: ps, v :: vs => (ev p).bind fun w => (rowMatches ev ps vs).map (decide (w = v) && ·)
  | _, _ => .val false false

/-- The first matching row. -/
def pick (ev : ExprId → Res Value) (values : List Value) : List Row → Res (Option Nat)
  | [] => .val none false
  | (row, target) :: rest => (rowMatches ev row values).bind fun hit =>
    if hit then .val (some target) false else pick ev values rest

def entry (branch : Branch) (e : ExprId) : Option (Option Value) := branch.lookup e

def eval (lang : Lang) (look : Look) : Nat → Ctx → Locals → ExprId → Res Value
  | 0, _, _, _ => .error
  | n + 1, c, l, e =>
    match entry c.branch e with
    | some (some v) => .val v false
    | some none => .blocked
    | none =>
      match lang.node e with
      | .lit v => .val v false
      | .var x => match l.lookup x with
        | some v => .val v false
        | none => .error
      | .alias e => eval lang look n c l e
      | .binding o e => eval lang look n { c with order := some o } l e
      | .tuple es => (Res.seq (es.map (eval lang look n c l))).map .tuple
      | .list es => (Res.seq (es.map (eval lang look n c l))).map .list
      | .index e i => (eval lang look n c l e).bind fun v =>
        match v with
        | .tuple vs => .val (Value.item vs i) false
        | .list vs => .val (Value.item vs i) false
        | .absent => .val .absent false
        | _ => .error
      | .read kind k =>
        (evalKey lang.node (fun e => (entry c.branch e).isSome) (eval lang look n c l) n k).bind
          fun v =>
            match v.address with
            | .key key => look kind c.order key
            | .absent => .val .absent false
            | .invalid => .error
      | .strict f es => (strictArgs (es.map (eval lang look n c l)) false).bind fun vs =>
        match vs with
        | none => .val .absent false
        | some vs => lang.op f vs
      | .inspect f es => (Res.seq (es.map (eval lang look n c l))).bind (lang.op f)
      | .choose b y z => (eval lang look n c l b).bind fun v =>
        match v with
        | .atom (.bool true) => eval lang look n c l y
        | .atom (.bool false) => eval lang look n c l z
        | .absent => .val .absent false
        | _ => .error
      | .find xs x b => (eval lang look n c l xs).bind fun v =>
        match v with
        | .list vs => findLoop (fun v => eval lang look n c ((x, v) :: l) b) vs
        | .absent => .val .absent false
        | _ => .error
      | .every xs x b => (eval lang look n c l xs).bind fun v =>
        match v with
        | .list vs => everyLoop (fun v => eval lang look n c ((x, v) :: l) b) vs
        | .absent => .val .absent false
        | _ => .error
      | .map xs x b => (eval lang look n c l xs).bind fun v =>
        match v with
        | .list vs => (Res.seq (vs.map fun v => eval lang look n c ((x, v) :: l) b)).map .list
        | .absent => .val .absent false
        | _ => .error
      | .filter xs x b => (eval lang look n c l xs).bind fun v =>
        match v with
        | .list vs =>
          (Res.seq (vs.map (keepIf fun v => eval lang look n c ((x, v) :: l) b))).map
            fun kept => .list kept.flatten
        | .absent => .val .absent false
        | _ => .error
      | .select inputs rows =>
        (distribute (fun c e => eval lang look n c l e) inputs c).bind fun combos =>
          (Res.seq (combos.map fun r =>
            (pick (eval lang look n (c.extend r.selected) l) r.values rows).bind fun target =>
              match target with
              | none => .error
              | some e => eval lang look n (c.extend r.selected) l e)).map fun vs =>
            if combos.any (·.distributed) then .alts (dedupe vs) else vs.headD .absent
      | .call f es => (Res.seq (es.map (eval lang look n c l))).bind fun vs =>
        eval lang look n { c with branch := c.branch.filter fun x => lang.closed x.1 }
          ((lang.params f).zip vs) (lang.body f)

/-! ## Stability

The same evaluation with more information (or more fuel) keeps its result. -/

/-- `b` may still leave selectors open that `b'` has settled. -/
inductive BranchRel (final : Bool) : Branch → Branch → Prop
  | nil : BranchRel final [] []
  | cons {e : ExprId} {v v' : Option Value} {b b' : Branch} :
    (v = v' ∨ (final = true ∧ v = none)) → BranchRel final b b' →
      BranchRel final ((e, v) :: b) ((e, v') :: b')

def OrderRel (final : Bool) (o o' : Option Nat) : Prop := o = o' ∨ (final = true ∧ o = none)

def CtxRel (final : Bool) (c c' : Ctx) : Prop :=
  OrderRel final c.order c'.order ∧ BranchRel final c.branch c'.branch

def LookRel (final : Bool) (look look' : Look) : Prop :=
  ∀ m o o' k, OrderRel final o o' → Res.Keeps final (look m o k) (look' m o' k)

theorem BranchRel.refl (f : Bool) (b : Branch) : BranchRel f b b := by
  induction b with
  | nil => exact .nil
  | cons x b ih => exact .cons (Or.inl rfl) ih

theorem CtxRel.refl (f : Bool) (c : Ctx) : CtxRel f c c := ⟨Or.inl rfl, BranchRel.refl f _⟩

theorem CtxRel.extend {f : Bool} {c c' : Ctx} (h : CtxRel f c c') (selected : Branch) :
    CtxRel f (c.extend selected) (c'.extend selected) := by
  refine ⟨h.1, ?_⟩
  induction selected with
  | nil => exact h.2
  | cons _ _ ih => exact .cons (Or.inl rfl) ih

theorem BranchRel.filter {f : Bool} {b b' : Branch} (h : BranchRel f b b') (p : ExprId → Bool) :
    BranchRel f (b.filter fun x => p x.1) (b'.filter fun x => p x.1) := by
  induction h with
  | nil => exact .nil
  | cons hx _ ih =>
    simp only [List.filter_cons]
    split
    · exact .cons hx ih
    · exact ih

/-- Related branches have the same entries, except for open selectors. -/
theorem BranchRel.entry {f : Bool} {b b' : Branch} (h : BranchRel f b b') (e : ExprId) :
    entry b e = entry b' e ∨ (f = true ∧ entry b e = some none ∧ (entry b' e).isSome) := by
  induction h with
  | nil => exact Or.inl rfl
  | @cons xe _ _ _ _ h2 _ ih =>
    simp only [YL.entry, List.lookup_cons] at ih ⊢
    cases he : e == xe with
    | true =>
      simp only [Option.some.injEq]
      rcases h2 with rfl | ⟨hf, rfl⟩
      · exact Or.inl rfl
      · exact Or.inr ⟨hf, rfl, by simp⟩
    | false => exact ih

theorem BranchRel.narrowed {f : Bool} {b b' : Branch} (h : BranchRel f b b') :
    (fun e => (YL.entry b' e).isSome) = (fun e => (YL.entry b e).isSome) := by
  funext e
  rcases h.entry e with h | ⟨_, h, h'⟩
  · rw [h]
  · simp [h, h']

open Res

theorem strictArgs_keeps {b : Bool} {ι : Type} {f f' : ι → Res Value} : ∀ {is : List ι} {w : Bool},
    (∀ i ∈ is, Keeps b (f i) (f' i)) →
    Keeps b (strictArgs (is.map f) w) (strictArgs (is.map f') w)
  | [], _, _ => Keeps.refl _ _
  | i :: is, w, h => by
    intro hg
    have hi := h i (by simp)
    have rest := fun w => strictArgs_keeps (w := w) fun j hj => h j (List.mem_cons_of_mem _ hj)
    simp only [List.map_cons] at hg ⊢
    have never : ∀ rs, ¬ Good true (strictArgs rs true) := by
      intro rs
      induction rs with
      | nil => simp [strictArgs, Good]
      | cons r rs ih =>
        rcases r with ⟨v, g⟩ | _ | _
        · cases v <;> simp only [strictArgs]
          · simp [Good]
          all_goals exact fun h => ih (good_bind (good_mark h)).1
        · exact ih
        · simp [strictArgs, Good]
    cases hr : f i with
    | val v g =>
      have hgi : Good b (f i) := by
        rw [hr]
        cases b
        · simp [Good]
        · rw [hr] at hg
          have : g = false := by
            obtain ⟨a, ha⟩ := hg
            cases v <;> simp only [strictArgs, mark_val] at ha
            · simp at ha; simp [ha.2]
            all_goals
              obtain ⟨_, _, h⟩ := ha
              cases g <;> simp at h ⊢
          subst this; exact ⟨v, rfl⟩
      rw [hi hgi, hr]
      rw [hr] at hg
      cases v <;> simp only [strictArgs] at hg ⊢
      all_goals rw [(rest w).map (good_mark hg)]
    | blocked =>
      rw [hr] at hg
      cases b
      · rw [hi (by rw [hr]; simp [Good]), hr]
        simp only [strictArgs] at hg ⊢
        exact rest true hg
      · exact absurd hg (never _)
    | error => rw [hr] at hg; cases b <;> simp [strictArgs, Good] at hg

theorem keyParts_keeps {b : Bool} {ι : Type} {f f' : ι → Res Value} : ∀ {is : List ι} {w : Bool},
    (∀ i ∈ is, Keeps b (f i) (f' i)) →
    Keeps b (keyParts (is.map f) w) (keyParts (is.map f') w)
  | [], _, _ => Keeps.refl _ _
  | i :: is, w, h => by
    intro hg
    have hi := h i (by simp)
    have rest := fun w => keyParts_keeps (w := w) fun j hj => h j (List.mem_cons_of_mem _ hj)
    simp only [List.map_cons] at hg ⊢
    have never : ∀ rs, ¬ Good true (keyParts rs true) := by
      intro rs
      induction rs with
      | nil => simp [keyParts, Good]
      | cons r rs ih =>
        rcases r with ⟨v, g⟩ | _ | _
        · simp only [keyParts]
          split
          · simp [Good]
          · simp [Good]
          · exact fun h => ih (good_bind (good_mark h)).1
        · exact ih
        · simp [keyParts, Good]
    cases hr : f i with
    | val v g =>
      have hgi : Good b (f i) := by
        rw [hr]
        cases b
        · simp [Good]
        · rw [hr] at hg
          have : g = false := by
            obtain ⟨a, ha⟩ := hg
            simp only [keyParts] at ha
            split at ha
            · simp at ha; simp [ha.2]
            · simp at ha
            · simp only [mark_val] at ha
              obtain ⟨_, _, h⟩ := ha
              cases g <;> simp at h ⊢
          subst this; exact ⟨v, rfl⟩
      rw [hi hgi, hr]
      rw [hr] at hg
      simp only [keyParts] at hg ⊢
      split <;> try rfl
      rename_i hk
      simp only [hk] at hg
      rw [(rest w).map (good_mark hg)]
    | blocked =>
      rw [hr] at hg
      cases b
      · rw [hi (by rw [hr]; simp [Good]), hr]
        simp only [keyParts] at hg ⊢
        exact rest true hg
      · exact absurd hg (never _)
    | error => rw [hr] at hg; cases b <;> simp [keyParts, Good] at hg

theorem evalKey_keeps {b : Bool} {node : ExprId → Node} {nar : ExprId → Bool}
    {ev ev' : ExprId → Res Value} (h : ∀ e, Keeps b (ev e) (ev' e)) :
    ∀ {d d' : Nat} (_ : d ≤ d') (e : ExprId),
      Keeps b (evalKey node nar ev d e) (evalKey node nar ev' d' e)
  | 0, _, _, _ => by intro hg; cases b <;> simp [evalKey, Good] at hg
  | d + 1, 0, hd, _ => absurd hd (by omega)
  | d + 1, d' + 1, hd, e => by
    simp only [evalKey]
    split
    · exact (keyParts_keeps fun i _ => evalKey_keeps h (by omega) i).map
    · exact h e

theorem findLoop_keeps {b : Bool} {f f' : Value → Res Value} (h : ∀ v, Keeps b (f v) (f' v)) :
    ∀ vs, Keeps b (findLoop f vs) (findLoop f' vs)
  | [] => Keeps.refl _ _
  | v :: vs => (h v).bind fun r => by
    split
    · exact findLoop_keeps h vs
    · exact Keeps.refl _ _

theorem everyLoop_keeps {b : Bool} {f f' : Value → Res Value} (h : ∀ v, Keeps b (f v) (f' v)) :
    ∀ vs, Keeps b (everyLoop f vs) (everyLoop f' vs)
  | [] => Keeps.refl _ _
  | v :: vs => (h v).bind fun r => by
    split
    · exact everyLoop_keeps h vs
    all_goals exact Keeps.refl _ _

theorem rowMatches_keeps {b : Bool} {f f' : ExprId → Res Value} (h : ∀ v, Keeps b (f v) (f' v)) :
    ∀ ps vs, Keeps b (rowMatches f ps vs) (rowMatches f' ps vs)
  | [], [] => Keeps.refl _ _
  | none :: ps, _ :: vs => by simpa only [rowMatches] using rowMatches_keeps h ps vs
  | some p :: ps, v :: vs => by
    simp only [rowMatches]
    exact (h p).bind fun w => (rowMatches_keeps h ps vs).map
  | [], _ :: _ => Keeps.refl _ _
  | none :: _, [] => Keeps.refl _ _
  | some _ :: _, [] => Keeps.refl _ _

theorem pick_keeps {b : Bool} {f f' : ExprId → Res Value} (h : ∀ v, Keeps b (f v) (f' v))
    (values : List Value) : ∀ rows, Keeps b (pick f values rows) (pick f' values rows)
  | [] => Keeps.refl _ _
  | (row, target) :: rest => by
    simp only [pick]
    refine (rowMatches_keeps h row values).bind fun hit => ?_
    split
    · exact Keeps.refl _ _
    · exact pick_keeps h values rest

theorem distribute_keeps {b : Bool} {ev ev' : Ctx → ExprId → Res Value}
    (h : ∀ c c' e, CtxRel b c c' → Keeps b (ev c e) (ev' c' e)) :
    ∀ is c c', CtxRel b c c' → Keeps b (distribute ev is c) (distribute ev' is c')
  | [], _, _, _ => Keeps.refl _ _
  | i :: is, c, c', hc => (h c c' i hc).bind fun _ =>
    (Keeps.seq fun _ _ => (distribute_keeps h is _ _ (hc.extend _)).map).map

/-- **Stability.** With `b = true`: once an evaluation is final, it has the same
result against every store that keeps the final answers of the first one, in
every branch that settles more selectors, and with more fuel. With `b = false`:
more fuel changes nothing but an exhausted evaluation. -/
theorem eval_keeps {lang : Lang} {b : Bool} {look look' : Look} (hl : LookRel b look look') :
    ∀ {n n' : Nat} (_ : n ≤ n') {c c' : Ctx} (_ : CtxRel b c c') (l : Locals) (e : ExprId),
      Keeps b (eval lang look n c l e) (eval lang look' n' c' l e)
  | 0, _, _, _, _, _, _, _ => by intro hg; cases b <;> simp [eval, Good] at hg
  | n + 1, 0, hn, _, _, _, _, _ => absurd hn (by omega)
  | n + 1, n' + 1, hn, c, c', hc, l, e => by
    have hn' : n ≤ n' := by omega
    have ih : ∀ {c c' : Ctx}, CtxRel b c c' → ∀ l e,
        Keeps b (eval lang look n c l e) (eval lang look' n' c' l e) :=
      fun hc l e => eval_keeps hl hn' hc l e
    simp only [eval]
    rcases hc.2.entry e with he | ⟨rfl, he, _⟩
    · rw [← he]
      split
      · exact Keeps.refl _ _
      · exact Keeps.refl _ _
      · split
        · exact Keeps.refl _ _
        · exact Keeps.refl _ _
        · exact ih hc l _
        · refine ih ?_ l _
          exact ⟨Or.inl rfl, hc.2⟩
        · exact (Keeps.seq fun i _ => ih hc l i).map
        · exact (Keeps.seq fun i _ => ih hc l i).map
        · exact (ih hc l _).bind fun _ => Keeps.refl _ _
        · rw [hc.2.narrowed]
          refine (evalKey_keeps (fun e => ih hc l e) hn' _).bind fun v => ?_
          split
          · exact hl _ _ _ _ hc.1
          · exact Keeps.refl _ _
          · exact Keeps.refl _ _
        · exact (strictArgs_keeps fun i _ => ih hc l i).bind fun _ => Keeps.refl _ _
        · exact (Keeps.seq fun i _ => ih hc l i).bind fun _ => Keeps.refl _ _
        · refine (ih hc l _).bind fun v => ?_
          split
          · exact ih hc l _
          · exact ih hc l _
          · exact Keeps.refl _ _
          · exact Keeps.refl _ _
        · refine (ih hc l _).bind fun v => ?_
          split
          · exact findLoop_keeps (fun v => ih hc _ _) _
          · exact Keeps.refl _ _
          · exact Keeps.refl _ _
        · refine (ih hc l _).bind fun v => ?_
          split
          · exact everyLoop_keeps (fun v => ih hc _ _) _
          · exact Keeps.refl _ _
          · exact Keeps.refl _ _
        · refine (ih hc l _).bind fun v => ?_
          split
          · exact (Keeps.seq fun v _ => ih hc _ _).map
          · exact Keeps.refl _ _
          · exact Keeps.refl _ _
        · refine (ih hc l _).bind fun v => ?_
          split
          · exact (Keeps.seq fun v _ => (ih hc _ _).bind fun _ => Keeps.refl _ _).map
          · exact Keeps.refl _ _
          · exact Keeps.refl _ _
        · refine (distribute_keeps (fun c c' e hc => ih hc l e) _ _ _ hc).bind fun combos => ?_
          refine (Keeps.seq fun r _ => ?_).map
          refine (pick_keeps (fun e => ih (hc.extend _) l e) _ _).bind fun target => ?_
          split
          · exact Keeps.refl _ _
          · exact ih (hc.extend _) l _
        · refine (Keeps.seq fun i _ => ih hc l i).bind fun vs => ?_
          refine ih ?_ _ _
          exact ⟨hc.1, hc.2.filter _⟩
    · rw [he]
      rintro ⟨a, ha⟩
      simp at ha

/-- More fuel only ever turns an exhausted evaluation into an answer. -/
theorem eval_fuel {lang : Lang} {look : Look} {n n' : Nat} (hn : n ≤ n') {c : Ctx} {l : Locals}
    {e : ExprId} {v : Value} {f : Bool} (h : eval lang look n c l e = .val v f) :
    eval lang look n' c l e = .val v f := by
  have hl : LookRel false look look := by
    intro m o o' k ho
    rcases ho with rfl | ⟨h, _⟩
    · exact Keeps.refl _ _
    · simp at h
  rw [eval_keeps hl hn (CtxRel.refl _ c) l e (by rw [h]; simp [Good]), h]

end YL
