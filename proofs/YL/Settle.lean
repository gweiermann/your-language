import YL.Footprint

/-!
# Settling

The engine evaluates all rules against the last store, then all footprints
against the new states, and repeats until nothing changes. It skips rules whose
inputs did not change, and a hypothetical query evaluates only the rules it
demands. `Step` allows all of that: every rule and every footprint is computed
again or kept, in any combination.

* `Run.later`: what is settled once never changes in a run.
* `Run.below`: it is part of every solution of the program.
* `Run.agree`: two runs that reach a solution settle the same rules, with the
  same contributions, whatever they evaluated first.
* `Solution.found`: in a solution, lookups find exactly what the rules write.
-/

namespace YL
open Res Pat

/-- Every rule waits, and every rule may still write every key. -/
def Store.start : Store := ⟨fun _ => ⟨[.waiting], false⟩, fun _ => .any⟩

structure Step (E : Engine) (s t : Store) : Prop where
  state : ∀ p, t.state p = s.state p ∨ t.state p = E.evalRule s p
  print : ∀ p, t.print p = s.print p ∨ t.print p = E.footprint s p

structure Run (E : Engine) (σ : Nat → Store) : Prop where
  start : σ 0 = .start
  step : ∀ n, Step E (σ n) (σ (n + 1))

/-- Nothing changes any more. -/
def Solution (E : Engine) (T : Store) : Prop :=
  ∀ p, T.state p = E.evalRule T p ∧ T.print p = E.footprint T p

namespace Engine

/-- The first half of a round of `settle`. -/
def evaluated (E : Engine) (s : Store) : Store := ⟨E.evalRule s, s.print⟩

/-- The second half: footprints, against the new states. -/
def printed (E : Engine) (s : Store) : Store := ⟨s.state, E.footprint s⟩

def round (E : Engine) (s : Store) : Store := E.printed (E.evaluated s)

theorem evaluated_step (E : Engine) (s : Store) : Step E s (E.evaluated s) :=
  ⟨fun _ => Or.inr rfl, fun _ => Or.inl rfl⟩

theorem printed_step (E : Engine) (s : Store) : Step E s (E.printed s) :=
  ⟨fun _ => Or.inl rfl, fun _ => Or.inr rfl⟩

/-- `settle` stops when a round changes nothing, and that is a solution. -/
theorem round_solution {E : Engine} {s : Store} (h : E.round s = s) : Solution E s := by
  have hs : s.state = E.evalRule s := by
    have := congrArg Store.state h; simpa [round, printed, evaluated] using this.symm
  have hm : E.evaluated s = s := by
    cases s; simp only [evaluated, Store.mk.injEq, and_true]; exact hs.symm
  have hp : s.print = E.footprint s := by
    have := congrArg Store.print h
    simp only [round, printed, hm] at this; exact this.symm
  exact fun p => ⟨congrFun hs p, congrFun hp p⟩

end Engine

theorem start_not_settled (p : Nat) : ¬ (Store.start.state p).Settled := by
  simp [Store.start, State.Settled]

namespace Run
variable {E : Engine} {σ : Nat → Store}

theorem state_origin (h : Run E σ) (p : Nat) {i : Nat} : ∀ {j : Nat}, i ≤ j →
    (σ j).state p = (σ i).state p ∨ ∃ r, i ≤ r ∧ r < j ∧ (σ j).state p = E.evalRule (σ r) p
  | 0, hij => by
    have : i = 0 := by omega
    subst this; exact Or.inl rfl
  | j + 1, hij => by
    by_cases he : i = j + 1
    · subst he; exact Or.inl rfl
    rcases (h.step j).state p with hs | hs
    · rcases h.state_origin p (i := i) (j := j) (by omega) with h' | ⟨r, h1, h2, h3⟩
      · exact Or.inl (hs.trans h')
      · exact Or.inr ⟨r, h1, by omega, hs.trans h3⟩
    · exact Or.inr ⟨j, by omega, by omega, hs⟩

theorem print_origin (h : Run E σ) (p : Nat) : ∀ j : Nat,
    (σ j).print p = .any ∨ ∃ r, r < j ∧ (σ j).print p = E.footprint (σ r) p
  | 0 => by rw [h.start]; exact Or.inl rfl
  | j + 1 => by
    rcases (h.step j).print p with hs | hs
    · rcases h.print_origin p j with h' | ⟨r, h1, h2⟩
      · exact Or.inl (hs.trans h')
      · exact Or.inr ⟨r, by omega, hs.trans h2⟩
    · exact Or.inr ⟨j, by omega, hs⟩

/-- A settled state was computed by an evaluation of its rule. -/
theorem settled_origin (h : Run E σ) {p j : Nat} (hs : ((σ j).state p).Settled) :
    ∃ r, r < j ∧ (σ j).state p = E.evalRule (σ r) p := by
  rcases h.state_origin p (Nat.zero_le j) with h' | ⟨r, _, h2, h3⟩
  · rw [h', h.start] at hs; exact absurd hs (start_not_settled p)
  · exact ⟨r, h2, h3⟩

/-- The stores of a run up to round `N`. -/
def Upto (σ : Nat → Store) (N : Nat) (s t : Store) : Prop :=
  ∃ i j, i ≤ j ∧ j ≤ N ∧ s = σ i ∧ t = σ j

theorem reaching (h : Run E σ) {N : Nat}
    (hl : ∀ i j, i ≤ j → j ≤ N → Later E (σ i) (σ j)) : Reaching E (Upto σ N) where
  later := by rintro _ _ ⟨i, j, hij, hj, rfl, rfl⟩; exact hl i j hij hj
  origin := by
    rintro _ _ ⟨i, j, hij, hj, rfl, rfl⟩ p
    rcases h.state_origin p hij with h' | ⟨r, h1, h2, h3⟩
    · exact Or.inl h'
    · exact Or.inr ⟨σ r, ⟨i, r, h1, by omega, rfl, rfl⟩, h3⟩

theorem later_next (h : Run E σ) {N : Nat} (hl : ∀ i j, i ≤ j → j ≤ N → Later E (σ i) (σ j)) :
    Later E (σ N) (σ (N + 1)) := by
  have hR := h.reaching hl
  have self : Upto σ N (σ N) (σ N) := ⟨N, N, by omega, by omega, rfl, rfl⟩
  have upto : ∀ r, r < N → Upto σ N (σ r) (σ N) := fun r hr => ⟨r, N, by omega, by omega, rfl, rfl⟩
  -- A settled rule would be evaluated to the same state once more.
  have again : ∀ p, ((σ N).state p).Settled → E.evalRule (σ N) p = (σ N).state p := by
    intro p hs
    obtain ⟨r, hr, ho⟩ := h.settled_origin hs
    rw [ho] at hs ⊢
    exact Engine.evalRule_stable (hl r N (by omega) (by omega)).look hs
  have prints : ∀ p k, ((σ (N + 1)).print p).accepts k = true → ((σ N).print p).accepts k = true := by
    intro p k hk
    rcases (h.step N).print p with hs | hs
    · rwa [hs] at hk
    · rcases h.print_origin p N with h' | ⟨r, hr, h'⟩
      · simp [h', accepts]
      · rw [h']; rw [hs] at hk
        exact Sub.accepts (Engine.footprint_anti hR (upto r hr) p) hk
  have settled : ∀ p, ((σ N).state p).Settled → (σ (N + 1)).state p = (σ N).state p := by
    intro p hs
    rcases (h.step N).state p with h' | h'
    · exact h'
    · rw [h', again p hs]
  refine ⟨prints, settled, Engine.look_rel prints settled ?_⟩
  intro p hs k vs hmem _
  rw [← again p hs] at hmem
  rcases (h.step N).print p with h' | h'
  · rw [h']
    rcases h.print_origin p N with h' | ⟨r, hr, h'⟩
    · simp [h', accepts]
    · rw [h']; exact Engine.footprint_covers hR (upto r hr) hmem
  · rw [h']; exact Engine.footprint_covers hR self hmem

/-- **Nothing settled ever changes.** Later stores of a run keep every settled
rule, every final lookup and every excluded writer of earlier ones. -/
theorem later (h : Run E σ) {i j : Nat} (hij : i ≤ j) : Later E (σ i) (σ j) := by
  suffices ∀ N i j, i ≤ j → j ≤ N → Later E (σ i) (σ j) from this j i j hij (Nat.le_refl _)
  intro N
  induction N with
  | zero =>
    intro i j h1 h2
    have : i = j := by omega
    subst this; exact Later.refl E _
  | succ N ih =>
    intro i j h1 h2
    by_cases hj : j ≤ N
    · exact ih i j h1 hj
    have : j = N + 1 := by omega
    subst this
    by_cases hi : i = N + 1
    · subst hi; exact Later.refl E _
    · exact (ih i N (by omega) (Nat.le_refl _)).trans (h.later_next ih)

/-- The facts of a run that a given solution shares with it. -/
theorem below (h : Run E σ) {T : Store} (hT : Solution E T) (i : Nat) : Later E (σ i) T := by
  induction i using Nat.strongRecOn with
  | _ i ih =>
  let R : Store → Store → Prop := fun s t => t = T ∧ (s = T ∨ ∃ r, r < i ∧ s = σ r)
  have hR : Reaching E R := {
    later := by
      rintro s t ⟨rfl, rfl | ⟨r, hr, rfl⟩⟩
      · exact Later.refl E _
      · exact ih r hr
    origin := by
      rintro s t ⟨rfl, hs⟩ p
      exact Or.inr ⟨t, ⟨rfl, hs⟩, (hT p).1⟩ }
  have prints : ∀ p k, (T.print p).accepts k = true → ((σ i).print p).accepts k = true := by
    intro p k hk
    rcases h.print_origin p i with h' | ⟨r, hr, h'⟩
    · simp [h', accepts]
    · rw [h']; rw [(hT p).2] at hk
      exact Sub.accepts (Engine.footprint_anti hR ⟨rfl, Or.inr ⟨r, hr, rfl⟩⟩ p) hk
  have settled : ∀ p, ((σ i).state p).Settled → T.state p = (σ i).state p := by
    intro p hs
    obtain ⟨r, hr, ho⟩ := h.settled_origin hs
    rw [(hT p).1, ho]
    rw [ho] at hs
    exact Engine.evalRule_stable (ih r hr).look hs
  refine ⟨prints, settled, Engine.look_rel prints settled ?_⟩
  intro p hs k vs hmem _
  rw [← settled p hs, (hT p).1] at hmem
  rw [(hT p).2]
  exact Engine.footprint_covers hR ⟨rfl, Or.inl rfl⟩ hmem

/-! ## What a reader may rely on -/

/-- **A final answer is final**, absence included: it holds in every later round
and in every solution. -/
theorem answer_final (h : Run E σ) {i : Nat} {m : Read} {o : Option Nat} {k : Key} {v : Value}
    (ha : E.look (σ i) m o k = .val v false) :
    (∀ j, i ≤ j → E.look (σ j) m o k = .val v false) ∧
      ∀ T, Solution E T → E.look T m o k = .val v false := by
  constructor
  · intro j hij
    rw [(h.later hij).look m o o k (Or.inl rfl) ⟨v, ha⟩, ha]
  · intro T hT
    rw [(h.below hT i).look m o o k (Or.inl rfl) ⟨v, ha⟩, ha]

/-- **The order of evaluation does not matter.** Two runs that both reached a
solution settled the same rules with the same contributions, and give the same
final answers. The runs may differ in every scheduling decision. -/
theorem agree {σ' : Nat → Store} (h : Run E σ) (h' : Run E σ') {n n' : Nat}
    (hs : Solution E (σ n)) (hs' : Solution E (σ' n')) :
    (∀ p, ((σ n).state p).Settled ∨ ((σ' n').state p).Settled →
      (σ n).state p = (σ' n').state p) ∧
    (∀ p k, ((σ n).print p).accepts k = ((σ' n').print p).accepts k) ∧
    ∀ m o k v, E.look (σ n) m o k = .val v false ↔ E.look (σ' n') m o k = .val v false := by
  have h1 := h.below hs' n
  have h2 := h'.below hs n'
  refine ⟨?_, ?_, ?_⟩
  · rintro p (hp | hp)
    · exact (h1.settled p hp).symm
    · exact h2.settled p hp
  · intro p k
    exact Bool.eq_iff_iff.mpr ⟨h2.prints p k, h1.prints p k⟩
  · intro m o k v
    exact ⟨fun ha => (h.answer_final ha).2 _ hs', fun ha => (h'.answer_final ha).2 _ hs⟩

end Run

/-- **Lookups are sound and complete.** In a solution, `getAll` lists exactly the
values that some rule contributes to the key, wherever that rule is. -/
theorem Solution.found {E : Engine} {T : Store} (hT : Solution E T) {k : Key}
    (hk : E.assumed.lookup k = none) {o : Option Nat} {vs : List Value} {f : Bool}
    (ha : E.look T .getAll o k = .val (.list vs) f) (v : Value) :
    v ∈ vs ↔ ∃ p, p < E.rules.length ∧ v ∈ (T.state p).valuesAt k := by
  have hR : Reaching E fun s t => s = T ∧ t = T := {
    later := by rintro s t ⟨rfl, rfl⟩; exact Later.refl E _
    origin := by rintro s t ⟨rfl, rfl⟩ p; exact Or.inr ⟨t, ⟨rfl, rfl⟩, (hT p).1⟩ }
  simp only [Engine.look, hk, reduceCtorEq, false_and, ite_false, ite_true] at ha
  split at ha
  · simp only [val.injEq, Value.list.injEq] at ha
    rw [← ha.1]
    simp only [List.mem_flatMap, Engine.mem_writers]
    constructor
    · rintro ⟨p, ⟨hp, _⟩, hv⟩; exact ⟨p, hp, hv⟩
    · rintro ⟨p, hp, hv⟩
      obtain ⟨ws, hl, _⟩ := mem_valuesAt.mp hv
      rw [(hT p).1] at hl
      exact ⟨p, ⟨hp, by rw [(hT p).2]; exact Engine.footprint_covers hR ⟨rfl, rfl⟩ hl,
        Or.inl (by simp)⟩, hv⟩
  · simp at ha

end YL
