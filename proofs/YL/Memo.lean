import YL.Settle

/-!
# Running the model

A store is a function, so evaluating it round after round repeats all earlier
rounds. `Store.memo` keeps the results in arrays; `Store.memo_eq` shows that it
is the same store. The differential test runs exactly `Engine.round`.
-/

namespace YL

def kept {α : Type} (known : Array α) (f : Nat → α) (i : Nat) : α := (known[i]?).getD (f i)

theorem kept_eq {α : Type} (n : Nat) (f : Nat → α) : kept ((Array.range n).map f) f = f := by
  funext i
  simp only [kept, Array.getElem?_map]
  by_cases h : i < n
  · simp [h]
  · simp [h]

def Store.memo (n : Nat) (s : Store) : Store :=
  let states := (Array.range n).map s.state
  let prints := (Array.range n).map s.print
  ⟨kept states s.state, kept prints s.print⟩

theorem Store.memo_eq (n : Nat) (s : Store) : s.memo n = s := by
  simp [Store.memo, kept_eq]

namespace Engine

def next (E : Engine) (s : Store) : Store :=
  (E.printed ((E.evaluated s).memo E.rules.length)).memo E.rules.length

theorem next_eq (E : Engine) (s : Store) : E.next s = E.round s := by
  simp [next, round, Store.memo_eq]

/-- Whether a round changed one of the rules. -/
def unchanged (E : Engine) (s t : Store) : Bool :=
  E.ids.all fun p => decide (s.state p = t.state p) && decide (s.print p = t.print p)

/-- Rounds until nothing changes, at most `n`. -/
def settle (E : Engine) : Nat → Store → Option Store
  | 0, _ => none
  | n + 1, s =>
    let t := E.next s
    if E.unchanged s t then some t else E.settle n t

/-! `settle` stops at a solution: a round only reads the rules of the program. -/

/-- Two stores with the same rules. -/
def Alike (E : Engine) (s t : Store) : Prop :=
  ∀ p ∈ E.ids, s.state p = t.state p ∧ s.print p = t.print p

variable {E : Engine} {s t : Store}

theorem writers_congr (h : E.Alike s t) (m : Read) (o : Option Nat) (k : Key) :
    E.writers s m o k = E.writers t m o k := by
  refine List.filter_congr fun p hp => ?_
  rw [(h p hp).2]

theorem flatMap_congr {α β : Type} {f g : α → List β} : ∀ {l : List α},
    (∀ a ∈ l, f a = g a) → l.flatMap f = l.flatMap g
  | [], _ => rfl
  | a :: l, h => by
    simp only [List.flatMap_cons]
    rw [h a (by simp), flatMap_congr fun b hb => h b (by simp [hb])]

theorem look_congr (h : E.Alike s t) : E.look s = E.look t := by
  funext m o k
  have hs : ∀ p ∈ E.writers t m o k, s.state p = t.state p := fun p hp =>
    (h p (List.mem_filter.mp hp).1).1
  have h1 : ((E.writers t m o k).flatMap fun p => (s.state p).valuesAt k) =
      (E.writers t m o k).flatMap fun p => (t.state p).valuesAt k :=
    flatMap_congr fun p hp => by rw [hs p hp]
  have h2 : ((E.writers t m o k).all fun p => decide (Leaf.waiting ∉ (s.state p).leaves)) =
      (E.writers t m o k).all fun p => decide (Leaf.waiting ∉ (t.state p).leaves) := by
    rw [Bool.eq_iff_iff, List.all_eq_true, List.all_eq_true]
    exact forall_congr' fun p => forall_congr' fun hp => by rw [hs p hp]
  have h3 : ((E.writers t m o k).any fun p => (s.state p).approx) =
      (E.writers t m o k).any fun p => (t.state p).approx := by
    rw [Bool.eq_iff_iff, List.any_eq_true, List.any_eq_true]
    exact exists_congr fun p => and_congr_right fun hp => by rw [hs p hp]
  simp only [look, writers_congr h, h1, h2, h3]

theorem evalRule_congr (h : E.Alike s t) : E.evalRule s = E.evalRule t := by
  have hv : E.evAt s = E.evAt t := by funext rule b e; simp only [evAt, look_congr h]
  have hk : E.evKeyAt s = E.evKeyAt t := by funext rule b e; simp only [evKeyAt, hv]
  funext p
  simp only [evalRule, outcome, hv, hk]

theorem known_congr (h : E.Alike s t) : E.known s = E.known t := by
  funext l b e
  simp only [known, look_congr h]

theorem branches_congr (h : E.Alike s t) : E.branches s = E.branches t := by
  funext rule
  simp only [branches, known_congr h]

theorem readPat_congr (h : E.Alike s t) (value : Branch → ExprId → Pat) (key : Pat) :
    E.readPat s value key = E.readPat t value key := by
  simp only [readPat, branches_congr h]
  congr 2
  refine flatMap_congr fun p hp => ?_
  rw [(h p hp).1, (h p hp).2]

theorem absExpr_congr (h : E.Alike s t) : ∀ d, E.absExpr s d = E.absExpr t d
  | 0 => rfl
  | d + 1 => by
    funext b l e
    simp only [absExpr, absExpr_congr h d, known_congr h, readPat_congr h]

theorem footprint_congr (h : E.Alike s t) : E.footprint s = E.footprint t := by
  funext p
  simp only [footprint, branches_congr h, absExpr_congr h]

theorem round_congr (h : E.Alike s t) : E.round s = E.round t := by
  have h' : E.Alike (E.evaluated s) (E.evaluated t) := fun p hp =>
    ⟨congrFun (evalRule_congr h) p, (h p hp).2⟩
  simp only [round, printed, footprint_congr h']
  simp only [evaluated, evalRule_congr h]

/-- What `settle` returns is a solution. -/
theorem settle_solution : ∀ {n : Nat} {s T : Store}, E.settle n s = some T → Solution E T
  | 0, _, _, h => by simp [settle] at h
  | n + 1, s, T, h => by
    simp only [settle] at h
    split at h
    · rename_i hu
      simp only [Option.some.injEq] at h
      subst h
      refine round_solution ?_
      have : E.Alike s (E.next s) := fun p hp => by
        simpa using List.all_eq_true.mp hu p hp
      rw [← round_congr this, next_eq]
    · exact settle_solution h

/-- A run can go on with any step. -/
theorem reached_step {σ : Nat → Store} (h : Run E σ) {i : Nat} (ht : Step E (σ i) t) :
    ∃ σ', Run E σ' ∧ σ' (i + 1) = t := by
  refine ⟨fun j => if j ≤ i then σ j else t, ⟨by simpa using h.start, fun j => ?_⟩, ite_eq_right (by omega)⟩
  by_cases h1 : j + 1 ≤ i
  · have : j ≤ i := by omega
    simpa [h1, this] using h.step j
  by_cases h2 : j ≤ i
  · have : j = i := by omega
    subst this
    simpa [show ¬ j + 1 ≤ j by omega] using ht
  · simpa [h1, h2] using (⟨fun _ => Or.inl rfl, fun _ => Or.inl rfl⟩ : Step E t t)

theorem settle_reached_from : ∀ {n : Nat} {s T : Store}, E.settle n s = some T →
    (∃ σ i, Run E σ ∧ σ i = s) → ∃ σ i, Run E σ ∧ σ i = T
  | 0, _, _, h, _ => by simp [settle] at h
  | n + 1, s, T, h, ⟨σ, i, hσ, hi⟩ => by
    obtain ⟨σ₁, h₁, hi₁⟩ := reached_step hσ (evaluated_step E (σ i))
    obtain ⟨σ₂, h₂, hi₂⟩ := reached_step h₁ (printed_step E (σ₁ (i + 1)))
    have hr : ∃ σ i, Run E σ ∧ σ i = E.next s := ⟨σ₂, _, h₂, by rw [hi₂, hi₁, hi, next_eq, round]⟩
    simp only [settle] at h
    split at h
    · simp only [Option.some.injEq] at h
      exact h ▸ hr
    · exact settle_reached_from h hr

/-- `settle` is a run, so what the theorems say about runs holds for it. -/
theorem settle_reached {n : Nat} {T : Store} (h : E.settle n .start = some T) :
    ∃ σ i, Run E σ ∧ σ i = T :=
  settle_reached_from h ⟨fun _ => .start, 0, ⟨rfl, fun _ => ⟨fun _ => Or.inl rfl, fun _ => Or.inl rfl⟩⟩, rfl⟩

end Engine
end YL
