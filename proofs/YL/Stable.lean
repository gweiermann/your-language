import YL.Engine

/-!
# A settled rule stays settled

`Later s t` says that `t` knows at least what `s` knows. Final lookups keep their
answer (`look_rel`), so a settled rule evaluates to the same contributions
against every later store (`evalRule_stable`).
-/

namespace YL
open Res

/-! ## Sequences -/

theorem Res.seq_mem {α ι : Type} {f : ι → Res α} : ∀ {is : List ι} {as : List α} {g : Bool},
    Res.seq (is.map f) = .val as g →
      (∀ i ∈ is, ∃ a ∈ as, ∃ g', f i = .val a g' ∧ (g = false → g' = false)) ∧
      (∀ a ∈ as, ∃ i ∈ is, ∃ g', f i = .val a g' ∧ (g = false → g' = false))
  | [], as, g, h => by simp [Res.seq] at h; simp [h.1]
  | j :: js, as, g, h => by
    simp only [List.map_cons, Res.seq, bind_val, map_val] at h
    obtain ⟨a, f₁, f₂, ha, ⟨rest, hr, rfl⟩, rfl⟩ := h
    obtain ⟨h1, h2⟩ := seq_mem hr
    constructor
    · intro i hi
      rcases List.mem_cons.mp hi with rfl | hi
      · exact ⟨a, by simp, f₁, ha, by cases f₁ <;> simp⟩
      · obtain ⟨b, hb, g', hg, hf⟩ := h1 i hi
        refine ⟨b, by simp [hb], g', hg, fun h => hf ?_⟩
        cases f₁ <;> simp at h; exact h
    · intro b hb
      rcases List.mem_cons.mp hb with rfl | hb
      · exact ⟨j, by simp, f₁, ha, by cases f₁ <;> simp⟩
      · obtain ⟨i, hi, g', hg, hf⟩ := h2 b hb
        refine ⟨i, by simp [hi], g', hg, fun h => hf ?_⟩
        cases f₁ <;> simp at h; exact h

theorem Res.seq_stable {α ι : Type} {f f' : ι → Res α} : ∀ {is : List ι} {as : List α},
    Res.seq (is.map f) = .val as false →
      (∀ i ∈ is, ∀ a ∈ as, f i = .val a false → f' i = .val a false) →
        Res.seq (is.map f') = .val as false
  | [], as, h, _ => by simpa [Res.seq] using h
  | j :: js, as, h, hs => by
    simp only [List.map_cons, Res.seq, bind_val, map_val] at h
    obtain ⟨a, f₁, f₂, ha, ⟨rest, hr, rfl⟩, hf⟩ := h
    have hf₁ : f₁ = false := by cases f₁ <;> simp at hf ⊢
    have hf₂ : f₂ = false := by cases f₁ <;> cases f₂ <;> simp at hf ⊢
    subst hf₁ hf₂
    have h1 := hs j (by simp) a (by simp) ha
    have h2 := seq_stable hr fun i hi b hb => hs i (by simp [hi]) b (by simp [hb])
    simp [Res.seq, h1, h2, Res.bind, Res.map, mark]

/-! ## Later stores -/

structure Later (E : Engine) (s t : Store) : Prop where
  prints : ∀ p k, (t.print p).accepts k = true → (s.print p).accepts k = true
  settled : ∀ p, (s.state p).Settled → t.state p = s.state p
  look : LookRel true (E.look s) (E.look t)

theorem Later.refl (E : Engine) (s : Store) : Later E s s where
  prints _ _ h := h
  settled _ _ := rfl
  look := by
    rintro m o o' k (rfl | ⟨_, rfl⟩)
    · exact Keeps.refl _ _
    · by_cases hm : m = .earlier
      · subst hm; rintro ⟨a, ha⟩; simp [Engine.look] at ha
      · have : E.writers s m none k = E.writers s m o' k := by
          have hm' : (m != .earlier) = true := by simp [hm]
          simp [Engine.writers, hm']
        have : E.look s m none k = E.look s m o' k := by
          simp only [Engine.look, hm, false_and, ite_false, this]
        rw [this]; exact Keeps.refl _ _

theorem Later.trans {E : Engine} {s t u : Store} (h : Later E s t) (h' : Later E t u) :
    Later E s u where
  prints p k hk := h.prints p k (h'.prints p k hk)
  settled p hp := by
    have := h.settled p hp
    rw [h'.settled p (this ▸ hp), this]
  look m o o' k ho := by
    intro hg
    have h1 := h.look m o o' k ho hg
    rw [h'.look m o' o' k (Or.inl rfl) (h1 ▸ hg), h1]

/-- What settled rules of `s` have written is still found through `t`'s footprints. -/
def Kept (s t : Store) : Prop :=
  ∀ p, (s.state p).Settled → ∀ k vs, Leaf.wrote k vs ∈ (s.state p).leaves → vs ≠ [] →
    (t.print p).accepts k = true

theorem dedupe_nil {vs : List Value} (h : vs = []) : dedupe vs = [] := by subst h; rfl

theorem mem_dedupe {v : Value} : ∀ {vs : List Value}, v ∈ dedupe vs ↔ v ∈ vs
  | [] => by simp [dedupe]
  | w :: vs => by
    simp only [dedupe, List.mem_cons, List.mem_filter, mem_dedupe (vs := vs), decide_eq_true_eq]
    by_cases h : v = w <;> simp [h]

theorem mem_valuesAt {st : State} {k : Key} {v : Value} :
    v ∈ st.valuesAt k ↔ ∃ vs, Leaf.wrote k vs ∈ st.leaves ∧ v ∈ vs := by
  simp only [State.valuesAt, mem_dedupe, List.mem_flatMap]
  constructor
  · rintro ⟨leaf, hl, hv⟩
    cases leaf with
    | waiting => simp [Leaf.valuesAt] at hv
    | wrote key vs =>
      simp only [Leaf.valuesAt] at hv
      split at hv
      · rename_i h; subst h; exact ⟨vs, hl, hv⟩
      · simp at hv
  · rintro ⟨vs, hl, hv⟩
    exact ⟨_, hl, by simpa [Leaf.valuesAt] using hv⟩

theorem flatMap_congr' {α β : Type} {f g : α → List β} : ∀ {l : List α},
    (∀ a ∈ l, f a = g a) → l.flatMap f = l.flatMap g
  | [], _ => rfl
  | a :: l, h => by
    simp only [List.flatMap_cons]
    rw [h a (by simp), flatMap_congr' fun b hb => h b (by simp [hb])]

theorem flatMap_filter' {α β : Type} (P : α → Bool) (f : α → List β) (l : List α) :
    (l.filter P).flatMap f = l.flatMap fun a => if P a then f a else [] := by
  induction l with
  | nil => rfl
  | cons a l ih => simp only [List.filter_cons]; split <;> simp_all

namespace Engine
variable {E : Engine}

theorem mem_writers {s : Store} {m : Read} {o : Option Nat} {k : Key} {p : Nat} :
    p ∈ E.writers s m o k ↔ p < E.rules.length ∧ (s.print p).accepts k = true ∧
      (m ≠ .earlier ∨ ((E.rules[p]?).map (visible o)).getD false = true) := by
  simp [writers, ids]

theorem look_rel {s t : Store}
    (prints : ∀ p k, (t.print p).accepts k = true → (s.print p).accepts k = true)
    (settled : ∀ p, (s.state p).Settled → t.state p = s.state p) (kept : Kept s t) :
    LookRel true (E.look s) (E.look t) := by
  intro m o o' k ho ⟨v, hv⟩
  by_cases hm : m = .earlier ∧ o = none
  · simp [look, hm] at hv
  have ho' : ¬ (m = .earlier ∧ o' = none) := by
    rintro ⟨rfl, rfl⟩
    rcases ho with rfl | ⟨_, rfl⟩ <;> simp at hm
  simp only [look, hm, ho', ite_false] at hv ⊢
  cases ha : E.assumed.lookup k with
  | some a => rfl
  | none =>
    simp only [ha] at hv ⊢
    by_cases hf : m = .facts
    · simp [hf] at hv
    simp only [hf, ite_false] at hv ⊢
    -- Every writer is settled, so later stores agree on all of them.
    have hw : ∀ p ∈ E.writers s m o k, (s.state p).Settled := by
      split at hv
      · rename_i hall
        have happrox : (E.writers s m o k).any (fun p => (s.state p).approx) = false := by
          split at hv
          · simp only [val.injEq] at hv; exact hv.2
          · split at hv
            · simp only [val.injEq] at hv; exact hv.2
            · simp only [val.injEq] at hv; exact hv.2
            · simp at hv
        intro p hp
        simp only [List.all_eq_true, decide_eq_true_eq] at hall
        simp only [List.any_eq_false] at happrox
        exact ⟨by simpa using happrox p hp, hall p hp⟩
      · simp at hv
    have vis : ∀ p : Nat, (m != .earlier || ((E.rules[p]?).map (visible o')).getD false) =
        (m != .earlier || ((E.rules[p]?).map (visible o)).getD false) := by
      intro p
      rcases ho with rfl | ⟨_, rfl⟩
      · rfl
      · have : (m != .earlier) = true := bne_iff_ne.mpr fun h => hm ⟨h, rfl⟩
        rw [this]; rfl
    have sub : ∀ p ∈ E.writers t m o' k, p ∈ E.writers s m o k := by
      intro p hp
      simp only [writers, List.mem_filter, Bool.and_eq_true] at hp ⊢
      exact ⟨hp.1, prints p k hp.2.1, by rw [← vis]; exact hp.2.2⟩
    have found : (E.writers t m o' k).flatMap (fun p => (t.state p).valuesAt k) =
        (E.writers s m o k).flatMap (fun p => (s.state p).valuesAt k) := by
      simp only [writers, flatMap_filter']
      refine flatMap_congr' fun p hid => ?_
      simp only [vis]
      by_cases hs : ((s.print p).accepts k &&
          (m != .earlier || ((E.rules[p]?).map (visible o)).getD false)) = true
      · have hset := hw p (by simp only [writers, List.mem_filter]; exact ⟨hid, hs⟩)
        rw [settled p hset]
        by_cases ht : (t.print p).accepts k = true
        · simp only [Bool.and_eq_true] at hs
          simp [ht, hs.1, hs.2]
        · have hnil : (s.state p).valuesAt k = [] := by
            rw [List.eq_nil_iff_forall_not_mem]
            intro w hw'
            obtain ⟨vs, hl, hw'⟩ := mem_valuesAt.mp hw'
            exact ht (kept p hset k vs hl (by rintro rfl; simp at hw'))
          simp [hnil]
      · have ht : ((t.print p).accepts k &&
            (m != .earlier || ((E.rules[p]?).map (visible o)).getD false)) = false := by
          by_cases ht : (t.print p).accepts k = true
          · have := prints p k ht
            simp only [this, Bool.true_and] at hs
            simp only [ht, Bool.true_and]
            simpa using hs
          · simp [ht]
        simp [ht, hs]
    rw [found]
    have hall : (E.writers t m o' k).all (fun p => decide (Leaf.waiting ∉ (t.state p).leaves)) =
        true := by
      simp only [List.all_eq_true, decide_eq_true_eq]
      intro p hp
      have := hw p (sub p hp)
      rw [settled p this]; exact this.2
    have hall' : (E.writers s m o k).all (fun p => decide (Leaf.waiting ∉ (s.state p).leaves)) =
        true := by
      simp only [List.all_eq_true, decide_eq_true_eq]
      exact fun p hp => (hw p hp).2
    have hany : (E.writers t m o' k).any (fun p => (t.state p).approx) = false := by
      simp only [List.any_eq_false]
      intro p hp
      have := hw p (sub p hp)
      rw [settled p this, this.1]; simp
    have hany' : (E.writers s m o k).any (fun p => (s.state p).approx) = false := by
      simp only [List.any_eq_false]
      intro p hp
      rw [(hw p hp).1]; simp
    rw [hall, hall', hany, hany']

end Engine

/-! ## Rules -/

theorem split_nonempty {ev : Ev} : ∀ {is : List ExprId} {b : Branch}
    {combos : List (List (Option Value) × Branch)} {f : Bool},
    split ev is b = .val combos f → combos ≠ []
  | [], b, combos, f, h => by simp [split] at h; simp [← h.1]
  | i :: is, b, combos, f, h => by
    simp only [split] at h
    split at h
    · simp at h
    · obtain ⟨rest, hr, rfl⟩ := map_val.mp h
      have := split_nonempty hr
      simpa using this
    · rename_i v g _
      obtain ⟨g', h, _⟩ := mark_val.mp h
      obtain ⟨rss, hr, rfl⟩ := map_val.mp h
      obtain ⟨h1, _⟩ := seq_mem hr
      obtain ⟨m, hm⟩ : ∃ m, m ∈ v.members := by
        cases v with
        | alts vs => cases vs <;> simp [Value.members]
        | _ => simp [Value.members]
      obtain ⟨rs, hrs, g'', hmap, _⟩ := h1 m hm
      obtain ⟨rest, hrest, rfl⟩ := map_val.mp hmap
      have := split_nonempty hrest
      intro hnil
      rw [List.flatten_eq_nil_iff] at hnil
      exact this (by simpa using hnil _ hrs)

theorem allSome_cons {m : Value} {vs : List (Option Value)} :
    (allSome (some m :: vs)).isSome = (allSome vs).isSome := by
  simp [allSome]

theorem split_stable {ev ev' : Ev} (h : ∀ b e, Keeps true (ev b e) (ev' b e)) :
    ∀ {is : List ExprId} {b : Branch} {combos : List (List (Option Value) × Branch)},
      split ev is b = .val combos false → (∀ c ∈ combos, (allSome c.1).isSome = true) →
        split ev' is b = .val combos false
  | [], b, combos, hs, _ => by simpa [split] using hs
  | i :: is, b, combos, hs, hc => by
    have hne := split_nonempty hs
    simp only [split] at hs
    split at hs
    · simp at hs
    · obtain ⟨rest, hr, rfl⟩ := map_val.mp hs
      cases rest with
      | nil => simp at hne
      | cons r rest => have := hc (none :: r.1, r.2) (by simp); simp [allSome] at this
    · rename_i v g hv
      obtain ⟨g', hs, hg⟩ := mark_val.mp hs
      have hg1 : g = false := by cases g <;> simp at hg ⊢
      have hg2 : g' = false := by cases g <;> cases g' <;> simp at hg ⊢
      subst hg1 hg2
      obtain ⟨rss, hr, rfl⟩ := map_val.mp hs
      have hv' : ev' b i = .val v false := by rw [h b i ⟨v, hv⟩, hv]
      simp only [split, hv']
      refine mark_val.mpr ⟨false, map_val.mpr ⟨rss, ?_, rfl⟩, rfl⟩
      refine seq_stable hr fun m _ rs hrs hm => ?_
      obtain ⟨rest, hrest, rfl⟩ := map_val.mp hm
      refine map_val.mpr ⟨rest, split_stable h hrest fun c hcm => ?_, rfl⟩
      have := hc (some m :: c.1, c.2) (List.mem_flatten.mpr ⟨_, hrs, by
        simp only [List.mem_map]; exact ⟨c, hcm, rfl⟩⟩)
      rwa [allSome_cons] at this

/-- A result no later store changes: final, and no path waits. -/
def Clean (r : Res (List Path)) : Prop := ∃ ps, r = .val ps false ∧ ∀ x ∈ ps, x.waiting = false

theorem guardStep_stable {ev ev' : Ev} (h : ∀ b e, Keeps true (ev b e) (ev' b e)) {g : Guard}
    {r : Path} (hc : Clean (guardStep ev g r)) :
    r.waiting = false ∧ guardStep ev' g r = guardStep ev g r := by
  obtain ⟨ps, hps, hw⟩ := hc
  cases g with
  | cond e expected =>
    simp only [guardStep] at hps ⊢
    split at hps
    · simp at hps
    · simp at hps; subst hps; simp at hw
    · rename_i x f hx
      have hf : f = false := by
        split at hps <;> simp at hps
        · exact hps.2
        · exact hps.2.1
      subst hf
      rw [h _ _ ⟨_, hx⟩, hx]
      refine ⟨?_, rfl⟩
      split at hps <;> simp at hps
      · subst hps; exact hw r (by simp)
      · exact hps.2
    · rename_i f hx
      simp at hps
      rw [h _ _ ⟨_, by rw [hx, hps.2.1]⟩, hx]
      exact ⟨hps.2.2, rfl⟩
    · simp at hps
  | case inputs rows selected =>
    simp only [guardStep] at hps ⊢
    obtain ⟨combos, f₁, f₂, hsp, hseq, hf⟩ := bind_val.mp hps
    have hf₁ : f₁ = false := by cases f₁ <;> simp at hf ⊢
    have hf₂ : f₂ = false := by cases f₁ <;> cases f₂ <;> simp at hf ⊢
    subst hf₁ hf₂
    obtain ⟨pss, hseq', rfl⟩ := map_val.mp hseq
    obtain ⟨hm, _⟩ := seq_mem hseq'
    -- Every combination was decided, by selectors that are all settled.
    have key : ∀ c ∈ combos, (allSome c.1).isSome = true ∧ r.waiting = false ∧
        caseStep ev' rows selected r.waiting c = caseStep ev rows selected r.waiting c := by
      intro c hcm
      obtain ⟨pc, hpc, g', hstep, hg⟩ := hm c hcm
      have hg := hg rfl; subst hg
      have hpw : ∀ x ∈ pc, x.waiting = false :=
        fun x hx => hw x (List.mem_flatten.mpr ⟨pc, hpc, hx⟩)
      simp only [caseStep] at hstep ⊢
      split at hstep
      · simp at hstep; subst hstep; simp at hpw
      · rename_i values hvals
        rw [hvals]
        refine ⟨rfl, ?_⟩
        split at hstep
        · simp at hstep
        · simp at hstep; subst hstep; simp at hpw
        · rename_i target f hpick
          have hf : f = false ∧ r.waiting = false := by
            split at hstep <;> simp at hstep
            · obtain ⟨rfl, rfl⟩ := hstep; exact ⟨rfl, by simpa using hpw⟩
            · exact hstep.2
          obtain ⟨rfl, hrw⟩ := hf
          rw [pick_keeps (h c.2) values rows ⟨_, hpick⟩, hpick]
          exact ⟨hrw, rfl⟩
    have hne := split_nonempty hsp
    obtain ⟨c, hcm⟩ := List.exists_mem_of_ne_nil _ hne
    refine ⟨(key c hcm).2.1, ?_⟩
    rw [split_stable h hsp fun c hc => (key c hc).1, hsp]
    simp only [Res.bind]
    rw [List.map_congr_left fun c hc => (key c hc).2.2]

theorem runGuards_stable {ev ev' : Ev} (h : ∀ b e, Keeps true (ev b e) (ev' b e)) :
    ∀ {gs : List Guard} {rs : List Path}, Clean (runGuards ev gs rs) →
      (∀ r ∈ rs, r.waiting = false) ∧ runGuards ev' gs rs = runGuards ev gs rs
  | [], rs, ⟨ps, hps, hw⟩ => by simp [runGuards] at hps; subst hps; exact ⟨hw, rfl⟩
  | g :: gs, rs, ⟨ps, hps, hw⟩ => by
    simp only [runGuards] at hps ⊢
    obtain ⟨rss, f₁, f₂, hseq, hrest, hf⟩ := bind_val.mp hps
    have hf₁ : f₁ = false := by cases f₁ <;> simp at hf ⊢
    have hf₂ : f₂ = false := by cases f₁ <;> cases f₂ <;> simp at hf ⊢
    subst hf₁ hf₂
    obtain ⟨hw', hsame⟩ := runGuards_stable h (gs := gs) ⟨ps, hrest, hw⟩
    obtain ⟨hm, _⟩ := seq_mem hseq
    have key : ∀ r ∈ rs, r.waiting = false ∧ guardStep ev' g r = guardStep ev g r := by
      intro r hr
      obtain ⟨pr, hpr, g', hstep, hg⟩ := hm r hr
      have hg := hg rfl; subst hg
      exact guardStep_stable h ⟨pr, hstep, fun x hx => hw' x (List.mem_flatten.mpr ⟨pr, hpr, hx⟩)⟩
    refine ⟨fun r hr => (key r hr).1, ?_⟩
    rw [List.map_congr_left fun r hr => (key r hr).2, hseq]
    simp only [Res.bind, hsame]

theorem leafOf_stable {evKey evKey' ev ev' : Ev} (hk : ∀ b e, Keeps true (evKey b e) (evKey' b e))
    (h : ∀ b e, Keeps true (ev b e) (ev' b e)) {rule : Rule} {r : Path} {o : Option Leaf}
    (hl : leafOf evKey ev rule r = .val o false) (ho : o ≠ some .waiting) :
    r.waiting = false ∧ leafOf evKey' ev' rule r = .val o false := by
  simp only [leafOf] at hl ⊢
  split at hl
  · simp at hl; exact absurd hl.symm ho
  rename_i hw
  refine ⟨by simpa using hw, ?_⟩
  simp only [hw]
  split at hl
  · simp at hl
  · split at hl
    · simp at hl
    · simp at hl; exact absurd hl.symm ho
    · split at hl <;> simp at hl
      exact absurd hl.symm ho
  · rename_i key f hkey
    split at hl
    · simp at hl
    · rename_i hadr
      simp at hl; obtain ⟨rfl, rfl⟩ := hl
      rw [hk _ _ ⟨_, hkey⟩, hkey]
      simp [hadr]
    · rename_i k hadr
      split at hl
      · simp at hl
      · simp at hl; exact absurd hl.1.symm ho
      · rename_i v f' hv
        obtain ⟨g, hwr, hg⟩ := mark_val.mp hl
        have h1 : f = false := by cases f <;> simp at hg ⊢
        have h2 : f' = false := by cases f <;> cases f' <;> simp at hg ⊢
        subst h1 h2
        rw [hk _ _ ⟨_, hkey⟩, hkey, h _ _ ⟨_, hv⟩, hv]
        simpa [hadr] using hl

namespace Engine
variable {E : Engine}

theorem evAt_keeps {s t : Store} (h : LookRel true (E.look s) (E.look t)) (rule : Rule)
    (b : Branch) (e : ExprId) : Keeps true (E.evAt s rule b e) (E.evAt t rule b e) :=
  eval_keeps h (Nat.le_refl _) (CtxRel.refl _ _) _ _

/-- **A settled rule is settled for good.** -/
theorem evalRule_stable {s t : Store} (h : LookRel true (E.look s) (E.look t)) {p : Nat}
    (hs : (E.evalRule s p).Settled) : E.evalRule t p = E.evalRule s p := by
  simp only [evalRule] at hs ⊢
  split
  · rfl
  rename_i rule hrule
  simp only [hrule] at hs
  cases ho : E.outcome s rule with
  | blocked => simp [ho, State.Settled] at hs
  | error => simp [ho, State.Settled] at hs
  | val leaves f =>
    simp only [ho, State.Settled] at hs
    obtain ⟨rfl, hnw⟩ := hs
    suffices E.outcome t rule = .val leaves false by rw [this]
    simp only [outcome] at ho ⊢
    obtain ⟨rs, f₁, f₂, hrun, hseq, hf⟩ := bind_val.mp ho
    have hf₁ : f₁ = false := by cases f₁ <;> simp at hf ⊢
    have hf₂ : f₂ = false := by cases f₁ <;> cases f₂ <;> simp at hf ⊢
    subst hf₁ hf₂
    obtain ⟨hm, _⟩ := seq_mem hseq
    have hev := evAt_keeps h rule
    have hkey : ∀ b e, Keeps true (E.evKeyAt s rule b e) (E.evKeyAt t rule b e) :=
      fun b e => evalKey_keeps (hev b) (Nat.le_refl _) e
    have notWaiting : ∀ o ∈ leaves, o ≠ some Leaf.waiting := by
      rintro o ho rfl
      exact hnw (by simp only [List.mem_filterMap]; exact ⟨_, ho, rfl⟩)
    have key : ∀ r ∈ rs, r.waiting = false := by
      intro r hr
      obtain ⟨o, hmem, g, hl, hg⟩ := hm r hr
      have hg := hg rfl; subst hg
      exact (leafOf_stable hkey hev hl (notWaiting o hmem)).1
    rw [(runGuards_stable hev ⟨rs, hrun, key⟩).2, hrun]
    refine bind_val.mpr ⟨rs, false, false, rfl, ?_, rfl⟩
    exact seq_stable hseq fun r hr o hmem hl =>
      (leafOf_stable hkey hev hl (notWaiting o hmem)).2

end Engine
end YL
