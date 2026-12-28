import YL.Settle

/-!
# Skipping and isolation

`evalRule_unchanged`: a rule only depends on the lookups it makes. When their
answers are the same as last time, so are its contributions, and the engine may
skip it (`inputs_unchanged`). The same holds for cached function calls.

`Engine.assume`: a hypothetical query is the same program with some keys
answered by assumptions.
-/

namespace YL
open Res Pat

/-! ## The lookups an evaluation makes -/

/-- A store that fails on every lookup outside `reads`. -/
def Look.only (reads : Read → Option Nat → Key → Bool) (look : Look) : Look :=
  fun m o k => if reads m o k then look m o k else .error

/-- Two stores that answer the lookups in `reads` alike. -/
def SameAnswers (reads : Read → Option Nat → Key → Bool) (look look' : Look) : Prop :=
  ∀ m o k, reads m o k = true → look m o k = look' m o k

theorem only_rel {reads : Read → Option Nat → Key → Bool} {look look' : Look}
    (h : SameAnswers reads look look') : LookRel false (look.only reads) look' := by
  rintro m o o' k (rfl | ⟨h', _⟩)
  · intro hg
    simp only [Look.only] at hg ⊢
    split
    · exact (h m o k (by assumption)).symm
    · rename_i hr; simp [hr, Good] at hg
  · simp at h'

/-- An evaluation that makes only the lookups in `reads` has the same result
against every store that answers those alike. -/
theorem eval_unchanged {lang : Lang} {reads : Read → Option Nat → Key → Bool} {look look' : Look}
    (h : SameAnswers reads look look') {n : Nat} {c : Ctx} {l : Locals} {e : ExprId}
    (hr : eval lang (look.only reads) n c l e ≠ .error) :
    eval lang look' n c l e = eval lang look n c l e := by
  have h1 := eval_keeps (lang := lang) (only_rel h) (Nat.le_refl n) (CtxRel.refl false c) l e hr
  have h2 := eval_keeps (lang := lang) (only_rel (reads := reads) (look := look) (look' := look)
    fun _ _ _ _ => rfl) (Nat.le_refl n) (CtxRel.refl false c) l e hr
  rw [h1, h2]

theorem Res.Keeps.mark {α : Type} {b : Bool} {r r' : Res α} (f : Bool) (h : Keeps b r r') :
    Keeps b (r.mark f) (r'.mark f) := fun hg => by rw [h (good_mark hg)]

theorem split_keeps {ev ev' : Ev} (h : ∀ b e, Keeps false (ev b e) (ev' b e)) :
    ∀ (is : List ExprId) (b : Branch), Keeps false (split ev is b) (split ev' is b)
  | [], _ => Keeps.refl _ _
  | i :: is, b => by
    intro hg
    simp only [split] at hg ⊢
    have hi := h b i
    cases hv : ev b i with
    | error => simp [hv, Good] at hg
    | blocked =>
      rw [hi (by simp [hv, Good]), hv]
      simp only [hv] at hg
      exact (split_keeps h is _).map hg
    | val v f =>
      rw [hi (by simp [hv, Good]), hv]
      simp only [hv] at hg
      exact (Keeps.seq fun m _ => (split_keeps h is _).map).map.mark f hg

theorem guardStep_keeps {ev ev' : Ev} (h : ∀ b e, Keeps false (ev b e) (ev' b e)) (g : Guard)
    (r : Path) : Keeps false (guardStep ev g r) (guardStep ev' g r) := by
  cases g with
  | cond e expected =>
    intro hg
    simp only [guardStep] at hg ⊢
    have hi := h r.branch e
    cases hv : ev r.branch e with
    | error => simp [hv, Good] at hg
    | _ => rw [hi (by simp [hv, Good]), hv]
  | case inputs rows selected =>
    simp only [guardStep]
    refine (split_keeps h _ _).bind fun combos => (Keeps.seq fun c _ => ?_).map
    intro hg
    simp only [caseStep] at hg ⊢
    split
    · rfl
    · rename_i values hvals
      simp only [hvals] at hg
      have hi := pick_keeps (h c.2) values rows
      cases hv : pick (ev c.2) values rows with
      | error => simp [hv, Good] at hg
      | _ => rw [hi (by simp [hv, Good]), hv]

theorem runGuards_keeps {ev ev' : Ev} (h : ∀ b e, Keeps false (ev b e) (ev' b e)) :
    ∀ (gs : List Guard) (rs : List Path), Keeps false (runGuards ev gs rs) (runGuards ev' gs rs)
  | [], _ => Keeps.refl _ _
  | g :: gs, _ => (Keeps.seq fun r _ => guardStep_keeps h g r).bind fun _ => runGuards_keeps h gs _

theorem leafOf_keeps {evKey evKey' ev ev' : Ev}
    (hk : ∀ b e, Keeps false (evKey b e) (evKey' b e)) (h : ∀ b e, Keeps false (ev b e) (ev' b e))
    (rule : Rule) (r : Path) : Keeps false (leafOf evKey ev rule r) (leafOf evKey' ev' rule r) := by
  intro hg
  simp only [leafOf] at hg ⊢
  split
  · rfl
  rename_i hw
  simp only [hw] at hg
  have hki := hk r.branch rule.key
  have hvi := h r.branch rule.value
  cases hkv : evKey r.branch rule.key with
  | error => simp [hkv, Good] at hg
  | blocked =>
    rw [hki (by simp [hkv, Good]), hkv]
    simp only [hkv] at hg ⊢
    cases hv : ev r.branch rule.value with
    | error => simp [hv, Good] at hg
    | _ => rw [hvi (by simp [hv, Good]), hv]
  | val key f =>
    rw [hki (by simp [hkv, Good]), hkv]
    simp only [hkv] at hg ⊢
    split <;> try rfl
    rename_i k hadr
    simp only [hadr] at hg
    cases hv : ev r.branch rule.value with
    | error => simp [hv, Good] at hg
    | _ => rw [hvi (by simp [hv, Good]), hv]

namespace Engine
variable (E : Engine)

def evBy (look : Look) (rule : Rule) : Ev := fun b e =>
  eval E.lang look E.fuel ⟨some rule.order, b⟩ [] e

def outcomeBy (look : Look) (rule : Rule) : Res (List (Option Leaf)) :=
  (runGuards (E.evBy look rule) rule.guards [⟨[], false⟩]).bind fun rs =>
    Res.seq (rs.map (leafOf
      (fun b e => evalKey E.lang.node (fun e => (entry b e).isSome) (E.evBy look rule b) E.fuel e)
      (E.evBy look rule) rule))

variable {E}

theorem outcomeBy_keeps {look look' : Look} (h : LookRel false look look') (rule : Rule) :
    Keeps false (E.outcomeBy look rule) (E.outcomeBy look' rule) := by
  have hev : ∀ b e, Keeps false (E.evBy look rule b e) (E.evBy look' rule b e) :=
    fun b e => eval_keeps h (Nat.le_refl _) (CtxRel.refl _ _) _ _
  exact (runGuards_keeps hev _ _).bind fun rs => Keeps.seq fun r _ =>
    leafOf_keeps (fun b e => evalKey_keeps (hev b) (Nat.le_refl _) e) hev rule r

/-- **Skipping is safe.** If a rule makes only the lookups in `reads`, and two
stores answer those alike, it contributes the same against both. -/
theorem evalRule_unchanged {s t : Store} {reads : Read → Option Nat → Key → Bool} {p : Nat}
    {rule : Rule} (hrule : E.rules[p]? = some rule)
    (hr : E.outcomeBy ((E.look s).only reads) rule ≠ .error)
    (h : SameAnswers reads (E.look s) (E.look t)) : E.evalRule t p = E.evalRule s p := by
  have h1 := outcomeBy_keeps (E := E) (only_rel h) rule hr
  have h2 := outcomeBy_keeps (E := E)
    (only_rel (reads := reads) (look := E.look s) (look' := E.look s) fun _ _ _ _ => rfl) rule hr
  have : E.outcome t rule = E.outcome s rule := h1.trans h2.symm
  simp only [evalRule, hrule, this]

/-! ## Hypothetical queries -/

/-- The program under assumptions; an inner assumption hides an outer one. -/
def assume (E : Engine) (as : List (Key × Value)) : Engine := { E with assumed := as ++ E.assumed }

theorem lookup_append {k : Key} {as bs : List (Key × Value)} :
    (as ++ bs).lookup k = (as.lookup k).or (bs.lookup k) := by
  induction as with
  | nil => simp
  | cons a as ih =>
    obtain ⟨k', v⟩ := a
    simp only [List.cons_append, List.lookup_cons, ih]
    split <;> simp

/-- An assumption replaces every contribution to its key. -/
theorem assume_get {as : List (Key × Value)} {k : Key} {v : Value} (h : as.lookup k = some v)
    (s : Store) (o : Option Nat) : (E.assume as).look s .get o k = .val v false := by
  simp [look, assume, lookup_append, h]

/-- A key assumed absent has no contributions. -/
theorem assume_absent {as : List (Key × Value)} {k : Key} (h : as.lookup k = some .absent)
    (s : Store) (o : Option Nat) : (E.assume as).look s .getAll o k = .val (.list []) false := by
  simp [look, assume, lookup_append, h, Value.contributions]

/-- Every other key is looked up as before. -/
theorem assume_other {as : List (Key × Value)} {k : Key} (h : as.lookup k = none)
    (s : Store) (m : Read) (o : Option Nat) : (E.assume as).look s m o k = E.look s m o k := by
  simp only [look, assume, lookup_append, h, Option.none_or]
  rfl

/-- **Demanding only some rules is safe.** A run under assumptions may evaluate
any selection of rules, in any order. A final answer is the one that evaluating
the whole program under these assumptions gives. -/
theorem hypothetical_sound {as : List (Key × Value)} {σ : Nat → Store}
    (h : Run (E.assume as) σ) {i : Nat} {m : Read} {k : Key} {v : Value}
    (ha : (E.assume as).look (σ i) m none k = .val v false) {T : Store}
    (hT : Solution (E.assume as) T) : (E.assume as).look T m none k = .val v false :=
  (h.answer_final ha).2 T hT

end Engine
end YL
