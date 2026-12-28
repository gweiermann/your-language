import YL.Stable

/-!
# The branches a rule can still act in

`branches_sound`: whenever a rule acts, now or against any later store, it does
so in a branch that refines one of the branches listed for it now.
`branches_anti`: later lists refine earlier ones.
-/

namespace YL
open Res

/-- `us` may still leave selectors open that `us'` has settled. -/
inductive Open : List (Option Value) → List (Option Value) → Prop
  | nil : Open [] []
  | cons {u u' : Option Value} {us us' : List (Option Value)} :
    (u = u' ∨ u = none) → Open us us' → Open (u :: us) (u' :: us')

abbrev Refines (b b' : Branch) : Prop := BranchRel true b b'

theorem Refines.trans {a b c : Branch} (h : Refines a b) (h' : Refines b c) : Refines a c := by
  induction h generalizing c with
  | nil => exact h'
  | cons hv _ ih =>
    cases h' with
    | cons hv' h' =>
      refine .cons ?_ (ih h')
      rcases hv with rfl | hv
      · exact hv'
      · exact Or.inr hv

theorem splitKnown_sound {known : Known} {ev : Ev}
    (hk : ∀ b b' i v, Refines b b' → known b i = some v → ev b' i = .val v false) :
    ∀ {is : List ExprId} {b b' : Branch} {combos : List (List (Option Value) × Branch)} {f : Bool},
      Refines b b' → split ev is b' = .val combos f →
        ∀ c ∈ combos, ∃ c₀ ∈ splitKnown known is b, Open c₀.1 c.1 ∧ Refines c₀.2 c.2
  | [], b, b', combos, f, hb, hs, c, hc => by
    simp [split] at hs; obtain ⟨rfl, _⟩ := hs
    simp at hc; subst hc
    exact ⟨([], b), by simp [splitKnown], .nil, hb⟩
  | i :: is, b, b', combos, f, hb, hs, c, hc => by
    simp only [split] at hs
    simp only [splitKnown]
    cases hki : known b i with
    | some v =>
      rw [hk _ _ _ _ hb hki] at hs
      obtain ⟨g, hs, _⟩ := mark_val.mp hs
      obtain ⟨rss, hr, rfl⟩ := map_val.mp hs
      obtain ⟨rs, hrs, hc⟩ := List.mem_flatten.mp hc
      obtain ⟨m, hm, g', hmap, _⟩ := (seq_mem hr).2 rs hrs
      obtain ⟨rest, hrest, rfl⟩ := map_val.mp hmap
      obtain ⟨c, hcr, rfl⟩ := List.mem_map.mp hc
      obtain ⟨c₀, h0, ho, hr0⟩ := splitKnown_sound hk (.cons (Or.inl rfl) hb) hrest c hcr
      exact ⟨(some m :: c₀.1, c₀.2),
        List.mem_flatMap.mpr ⟨m, hm, List.mem_map.mpr ⟨c₀, h0, rfl⟩⟩, .cons (Or.inl rfl) ho, hr0⟩
    | none =>
      split at hs
      · simp at hs
      · obtain ⟨rest, hrest, rfl⟩ := map_val.mp hs
        obtain ⟨c, hcr, rfl⟩ := List.mem_map.mp hc
        obtain ⟨c₀, h0, ho, hr0⟩ :=
          splitKnown_sound hk (b := (i, none) :: b) (.cons (Or.inl rfl) hb) hrest c hcr
        exact ⟨(none :: c₀.1, c₀.2), List.mem_map.mpr ⟨c₀, h0, rfl⟩, .cons (Or.inl rfl) ho, hr0⟩
      · obtain ⟨g, hs, _⟩ := mark_val.mp hs
        obtain ⟨rss, hr, rfl⟩ := map_val.mp hs
        obtain ⟨rs, hrs, hc⟩ := List.mem_flatten.mp hc
        obtain ⟨m, hm, g', hmap, _⟩ := (seq_mem hr).2 rs hrs
        obtain ⟨rest, hrest, rfl⟩ := map_val.mp hmap
        obtain ⟨c, hcr, rfl⟩ := List.mem_map.mp hc
        obtain ⟨c₀, h0, ho, hr0⟩ :=
          splitKnown_sound hk (b := (i, none) :: b) (.cons (Or.inr ⟨rfl, rfl⟩) hb) hrest c hcr
        exact ⟨(none :: c₀.1, c₀.2), List.mem_map.mpr ⟨c₀, h0, rfl⟩, .cons (Or.inr rfl) ho, hr0⟩

theorem splitKnown_anti {known known' : Known}
    (hk : ∀ b b' i v, Refines b b' → known b i = some v → known' b' i = some v) :
    ∀ {is : List ExprId} {b b' : Branch}, Refines b b' →
      ∀ c ∈ splitKnown known' is b', ∃ c₀ ∈ splitKnown known is b, Open c₀.1 c.1 ∧ Refines c₀.2 c.2
  | [], b, b', hb, c, hc => by
    simp [splitKnown] at hc; subst hc
    exact ⟨([], b), by simp [splitKnown], .nil, hb⟩
  | i :: is, b, b', hb, c, hc => by
    simp only [splitKnown] at hc ⊢
    cases hki : known b i with
    | some v =>
      rw [hk _ _ _ _ hb hki] at hc
      obtain ⟨m, hm, hc⟩ := List.mem_flatMap.mp hc
      obtain ⟨c, hcr, rfl⟩ := List.mem_map.mp hc
      obtain ⟨c₀, h0, ho, hr0⟩ := splitKnown_anti hk (.cons (Or.inl rfl) hb) c hcr
      exact ⟨(some m :: c₀.1, c₀.2),
        List.mem_flatMap.mpr ⟨m, hm, List.mem_map.mpr ⟨c₀, h0, rfl⟩⟩, .cons (Or.inl rfl) ho, hr0⟩
    | none =>
      split at hc
      · obtain ⟨m, hm, hc⟩ := List.mem_flatMap.mp hc
        obtain ⟨c, hcr, rfl⟩ := List.mem_map.mp hc
        obtain ⟨c₀, h0, ho, hr0⟩ :=
          splitKnown_anti hk (b := (i, none) :: b) (.cons (Or.inr ⟨rfl, rfl⟩) hb) c hcr
        exact ⟨(none :: c₀.1, c₀.2), List.mem_map.mpr ⟨c₀, h0, rfl⟩, .cons (Or.inr rfl) ho, hr0⟩
      · obtain ⟨c, hcr, rfl⟩ := List.mem_map.mp hc
        obtain ⟨c₀, h0, ho, hr0⟩ :=
          splitKnown_anti hk (b := (i, none) :: b) (.cons (Or.inl rfl) hb) c hcr
        exact ⟨(none :: c₀.1, c₀.2), List.mem_map.mpr ⟨c₀, h0, rfl⟩, .cons (Or.inl rfl) ho, hr0⟩

theorem Verdict.and_no {a b : Verdict} : a.and b = .no ↔ a = .no ∨ b = .no := by
  cases a <;> cases b <;> simp [Verdict.and]

theorem Verdict.and_sure {a b : Verdict} : a.and b = .sure ↔ a = .sure ∧ b = .sure := by
  cases a <;> cases b <;> simp [Verdict.and]

theorem rowVerdict_sound {known : ExprId → Option Value} {ev : ExprId → Res Value}
    (hk : ∀ i v, known i = some v → ev i = .val v false) :
    ∀ {row : List (Option ExprId)} {us us' : List (Option Value)} {values : List Value}
      {hit f : Bool}, Open us us' → allSome us' = some values →
        rowMatches ev row values = .val hit f →
          (rowVerdict known row us = .no → hit = false) ∧
          (rowVerdict known row us = .sure → hit = true)
  | [], [], _, values, hit, f, .nil, hv, hm => by
    simp [allSome] at hv; subst hv
    simp [rowMatches] at hm; simp [rowVerdict, hm.1]
  | [], u :: us, _, values, hit, f, .cons (u' := u') h ho, hv, hm => by
    cases u' with
    | none => simp [allSome] at hv
    | some u' =>
      simp only [allSome, Option.map_eq_some_iff] at hv
      obtain ⟨vs, _, rfl⟩ := hv
      simp [rowMatches] at hm; simp [rowVerdict, hm.1]
  | none :: ps, [], _, values, hit, f, .nil, hv, hm => by
    simp [allSome] at hv; subst hv
    simp [rowMatches] at hm; simp [rowVerdict, hm.1]
  | some p :: ps, [], _, values, hit, f, .nil, hv, hm => by
    simp [allSome] at hv; subst hv
    simp [rowMatches] at hm; simp [rowVerdict, hm.1]
  | none :: ps, u :: us, _, values, hit, f, .cons (u' := u') h ho, hv, hm => by
    cases u' with
    | none => simp [allSome] at hv
    | some u' =>
      simp only [allSome, Option.map_eq_some_iff] at hv
      obtain ⟨vs, hvs, rfl⟩ := hv
      simp only [rowMatches] at hm
      simpa only [rowVerdict] using rowVerdict_sound hk ho hvs hm
  | some p :: ps, u :: us, _, values, hit, f, .cons (u' := u') h ho, hv, hm => by
    cases u' with
    | none => simp [allSome] at hv
    | some u' =>
      simp only [allSome, Option.map_eq_some_iff] at hv
      obtain ⟨vs, hvs, rfl⟩ := hv
      simp only [rowMatches] at hm
      obtain ⟨w, f₁, f₂, hw, hrest, _⟩ := bind_val.mp hm
      obtain ⟨hit', hr, rfl⟩ := map_val.mp hrest
      obtain ⟨h1, h2⟩ := rowVerdict_sound hk ho hvs hr
      simp only [rowVerdict, Verdict.and_no, Verdict.and_sure]
      constructor
      · rintro (h' | h')
        · split at h'
          · rename_i w' v' hp
            have := hk _ _ hp; rw [hw] at this; simp at this
            have hu' : v' = u' := by
              rcases h with h | h <;> simp at h
              exact h
            split at h' <;> simp at h'
            rename_i hne
            rw [this.1, ← hu']; simp [hne]
          · simp at h'
        · simp [h1 h']
      · rintro ⟨h', h''⟩
        split at h'
        · rename_i w' v' hp
          have := hk _ _ hp; rw [hw] at this; simp at this
          have hu' : v' = u' := by
              rcases h with h | h <;> simp at h
              exact h
          split at h' <;> simp at h'
          rename_i heq
          rw [this.1, ← hu', h2 h'']; simp [heq]
        · simp at h'

theorem canPick_sound {known : ExprId → Option Value} {ev : ExprId → Res Value}
    (hk : ∀ i v, known i = some v → ev i = .val v false) {selected : Nat}
    {us us' : List (Option Value)} {values : List Value} (ho : Open us us')
    (hv : allSome us' = some values) : ∀ {rows : List Row} {f : Bool},
      pick ev values rows = .val (some selected) f → canPick known selected us rows = true
  | [], f, h => by simp [pick] at h
  | (row, target) :: rest, f, h => by
    simp only [pick] at h
    obtain ⟨hit, f₁, f₂, hm, hp, _⟩ := bind_val.mp h
    obtain ⟨h1, h2⟩ := rowVerdict_sound hk ho hv hm
    simp only [canPick]
    split
    · rename_i hno
      rw [h1 hno] at hp
      exact canPick_sound hk ho hv (by simpa using hp)
    · rename_i hsure
      rw [h2 hsure] at hp; simp at hp; simp [hp.1]
    · cases hit with
      | true => simp at hp; simp [hp.1]
      | false => simp [canPick_sound hk ho hv (by simpa using hp)]

theorem rowVerdict_anti {known known' : ExprId → Option Value}
    (hk : ∀ i v, known i = some v → known' i = some v) :
    ∀ {row : List (Option ExprId)} {us us' : List (Option Value)}, Open us us' →
      (rowVerdict known row us = .no → rowVerdict known' row us' = .no) ∧
      (rowVerdict known row us = .sure → rowVerdict known' row us' = .sure)
  | [], _, _, .nil => by simp [rowVerdict]
  | [], _, _, .cons _ _ => by simp [rowVerdict]
  | none :: _, _, _, .nil => by simp [rowVerdict]
  | some _ :: _, _, _, .nil => by simp [rowVerdict]
  | none :: ps, _, _, .cons _ ho => by simpa only [rowVerdict] using rowVerdict_anti hk ho
  | some p :: ps, u :: us, u' :: us', .cons h ho => by
    obtain ⟨h1, h2⟩ := rowVerdict_anti hk (row := ps) ho
    simp only [rowVerdict, Verdict.and_no, Verdict.and_sure]
    have same : ∀ w v, known p = some w → u = some v → known' p = some w ∧ u' = some v := by
      intro w v hp hu
      refine ⟨hk _ _ hp, ?_⟩
      rcases h with rfl | h
      · exact hu
      · simp [h] at hu
    constructor
    · rintro (h' | h')
      · left
        split at h'
        · rename_i w v hp
          obtain ⟨ha, hb⟩ := same w v hp rfl
          rw [ha, hb]; exact h'
        · simp at h'
      · exact Or.inr (h1 h')
    · rintro ⟨h', h''⟩
      refine ⟨?_, h2 h''⟩
      split at h'
      · rename_i w v hp
        obtain ⟨ha, hb⟩ := same w v hp rfl
        rw [ha, hb]; exact h'
      · simp at h'

theorem canPick_anti {known known' : ExprId → Option Value}
    (hk : ∀ i v, known i = some v → known' i = some v) {selected : Nat}
    {us us' : List (Option Value)} (ho : Open us us') : ∀ {rows : List Row},
      canPick known' selected us' rows = true → canPick known selected us rows = true
  | [], h => by simp [canPick] at h
  | (row, target) :: rest, h => by
    obtain ⟨h1, h2⟩ := rowVerdict_anti hk (row := row) ho
    simp only [canPick] at h ⊢
    have ih := canPick_anti hk (selected := selected) ho (rows := rest)
    cases hv : rowVerdict known row us with
    | no => simp only [h1 hv] at h; simpa using ih h
    | sure => simp only [h2 hv] at h; simpa using h
    | maybe =>
      cases hv' : rowVerdict known' row us' <;> simp only [hv', Bool.or_eq_true] at h ⊢
      · exact Or.inr (ih h)
      · exact h.imp id ih
      · exact Or.inl h

/-! ## Whole rules -/

theorem guardStep_waiting {ev : Ev} {g : Guard} {r : Path} {ps : List Path} {f : Bool}
    (h : guardStep ev g r = .val ps f) (hw : r.waiting = true) : ∀ x ∈ ps, x.waiting = true := by
  cases g with
  | cond e expected =>
    simp only [guardStep] at h
    split at h
    · simp at h
    · simp at h; simp [← h.1]
    · split at h <;> simp at h
      · simp [← h.1, hw]
      · simp [h.1]
    · simp at h; simp [h.1]
    · simp at h
  | case inputs rows selected =>
    simp only [guardStep] at h
    obtain ⟨combos, f₁, f₂, _, hseq, _⟩ := bind_val.mp h
    obtain ⟨pss, hseq', rfl⟩ := map_val.mp hseq
    intro x hx
    obtain ⟨pc, hpc, hx⟩ := List.mem_flatten.mp hx
    obtain ⟨c, _, g, hc, _⟩ := (seq_mem hseq').2 pc hpc
    simp only [caseStep] at hc
    split at hc
    · simp at hc; obtain ⟨rfl, _⟩ := hc; simp at hx; simp [hx]
    · split at hc
      · simp at hc
      · simp at hc; obtain ⟨rfl, _⟩ := hc; simp at hx; simp [hx]
      · split at hc <;> simp at hc
        · obtain ⟨rfl, _⟩ := hc; simp at hx; simp [hx, hw]
        · obtain ⟨rfl, _⟩ := hc; simp at hx

theorem guardStep_sound {known : Known} {ev : Ev}
    (hk : ∀ b b' i v, Refines b b' → known b i = some v → ev b' i = .val v false)
    {g : Guard} {b : Branch} {r : Path} (hb : Refines b r.branch) {ps : List Path} {f : Bool}
    (h : guardStep ev g r = .val ps f) {x : Path} (hx : x ∈ ps) (hw : x.waiting = false) :
    ∃ b₀ ∈ branchStep known g b, Refines b₀ x.branch := by
  cases g with
  | cond e expected =>
    simp only [guardStep] at h
    simp only [branchStep]
    split at h
    · simp at h
    · simp at h; obtain ⟨rfl, _⟩ := h; simp at hx; subst hx; simp at hw
    · rename_i y f' hy
      split at h
      · rename_i hye
        simp at h; obtain ⟨rfl, _⟩ := h; simp at hx; subst hx
        refine ⟨b, ?_, hb⟩
        split
        · rename_i z hz
          have := hk _ _ _ _ hb hz; rw [hy] at this; simp at this
          simp [← this.1, hye]
        · rename_i hz
          have := hk _ _ _ _ hb hz; rw [hy] at this; simp at this
        · simp
      · simp at h; obtain ⟨rfl, _⟩ := h; simp at hx
    · simp at h; obtain ⟨rfl, _⟩ := h; simp at hx
    · simp at h
  | case inputs rows selected =>
    simp only [guardStep] at h
    obtain ⟨combos, f₁, f₂, hsp, hseq, _⟩ := bind_val.mp h
    obtain ⟨pss, hseq', rfl⟩ := map_val.mp hseq
    obtain ⟨pc, hpc, hx⟩ := List.mem_flatten.mp hx
    obtain ⟨c, hcm, g, hc, _⟩ := (seq_mem hseq').2 pc hpc
    obtain ⟨c₀, h0, ho, hr⟩ := splitKnown_sound hk hb hsp c hcm
    simp only [caseStep] at hc
    split at hc
    · simp at hc; obtain ⟨rfl, _⟩ := hc; simp at hx; subst hx; simp at hw
    · rename_i values hvals
      split at hc
      · simp at hc
      · simp at hc; obtain ⟨rfl, _⟩ := hc; simp at hx; subst hx; simp at hw
      · rename_i target f' hpick
        split at hc <;> simp at hc
        · rename_i ht
          obtain ⟨rfl, _⟩ := hc; simp at hx; subst hx
          subst ht
          refine ⟨c₀.2, ?_, hr⟩
          simp only [branchStep, List.mem_map, List.mem_filter]
          exact ⟨c₀, ⟨h0, canPick_sound (fun i v h => hk _ _ i v hr h) ho hvals hpick⟩, rfl⟩
        · obtain ⟨rfl, _⟩ := hc; simp at hx

theorem runGuards_sound {known : Known} {ev : Ev}
    (hk : ∀ b b' i v, Refines b b' → known b i = some v → ev b' i = .val v false) :
    ∀ {gs : List Guard} {bs : List Branch} {rs ps : List Path} {f : Bool},
      (∀ r ∈ rs, r.waiting = false → ∃ b ∈ bs, Refines b r.branch) →
        runGuards ev gs rs = .val ps f → ∀ x ∈ ps, x.waiting = false →
          ∃ b ∈ runBranches known gs bs, Refines b x.branch
  | [], bs, rs, ps, f, hb, h, x, hx, hw => by
    simp [runGuards] at h; obtain ⟨rfl, _⟩ := h
    exact hb x hx hw
  | g :: gs, bs, rs, ps, f, hb, h, x, hx, hw => by
    simp only [runGuards] at h
    obtain ⟨rss, f₁, f₂, hseq, hrest, _⟩ := bind_val.mp h
    refine runGuards_sound hk (bs := bs.flatMap (branchStep known g)) ?_ hrest x hx hw
    intro y hy hyw
    obtain ⟨pr, hpr, hy⟩ := List.mem_flatten.mp hy
    obtain ⟨r, hr, g', hstep, _⟩ := (seq_mem hseq).2 pr hpr
    have hrw : r.waiting = false := by
      cases hrw : r.waiting with
      | false => rfl
      | true => have := guardStep_waiting hstep hrw y hy; simp [hyw] at this
    obtain ⟨b, hbm, hbr⟩ := hb r hr hrw
    obtain ⟨b₀, h0, h1⟩ := guardStep_sound hk hbr hstep hy hyw
    exact ⟨b₀, List.mem_flatMap.mpr ⟨b, hbm, h0⟩, h1⟩

theorem branchStep_anti {known known' : Known}
    (hk : ∀ b b' i v, Refines b b' → known b i = some v → known' b' i = some v)
    {g : Guard} {b b' : Branch} (hb : Refines b b') {x : Branch}
    (hx : x ∈ branchStep known' g b') : ∃ y ∈ branchStep known g b, Refines y x := by
  cases g with
  | cond e expected =>
    simp only [branchStep] at hx ⊢
    have hx' : x = b' := by
      split at hx
      · split at hx <;> simp at hx; exact hx
      · simp at hx
      · simpa using hx
    subst hx'
    refine ⟨b, ?_, hb⟩
    split
    · rename_i y hy
      rw [hk _ _ _ _ hb hy] at hx
      split
      · simp
      · rename_i hne; simp [hne] at hx
    · rename_i hy
      rw [hk _ _ _ _ hb hy] at hx; simp at hx
    · simp
  | case inputs rows selected =>
    simp only [branchStep, List.mem_map, List.mem_filter] at hx ⊢
    obtain ⟨c, ⟨hc, hp⟩, rfl⟩ := hx
    obtain ⟨c₀, h0, ho, hr⟩ := splitKnown_anti hk hb c hc
    exact ⟨c₀.2, ⟨c₀, ⟨h0, canPick_anti (fun i v h => hk _ _ i v hr h) ho hp⟩, rfl⟩, hr⟩

theorem runBranches_anti {known known' : Known}
    (hk : ∀ b b' i v, Refines b b' → known b i = some v → known' b' i = some v) :
    ∀ {gs : List Guard} {bs bs' : List Branch}, (∀ b' ∈ bs', ∃ b ∈ bs, Refines b b') →
      ∀ b' ∈ runBranches known' gs bs', ∃ b ∈ runBranches known gs bs, Refines b b'
  | [], _, _, hb => hb
  | g :: gs, bs, bs', hb => by
    simp only [runBranches]
    refine runBranches_anti hk ?_
    intro x hx
    obtain ⟨b', hb', hx⟩ := List.mem_flatMap.mp hx
    obtain ⟨b, hbm, hr⟩ := hb b' hb'
    obtain ⟨y, hy, hyx⟩ := branchStep_anti hk hr hx
    exact ⟨y, List.mem_flatMap.mpr ⟨b, hbm, hy⟩, hyx⟩

theorem runGuards_plain {ev : Ev} : ∀ {gs : List Guard} {rs ps : List Path} {f : Bool},
    gs.any Guard.isCase = false → (∀ r ∈ rs, r.branch = []) → runGuards ev gs rs = .val ps f →
      ∀ x ∈ ps, x.branch = []
  | [], rs, ps, f, _, hr, h => by simp [runGuards] at h; obtain ⟨rfl, _⟩ := h; exact hr
  | g :: gs, rs, ps, f, hg, hr, h => by
    simp only [List.any_cons, Bool.or_eq_false_iff] at hg
    simp only [runGuards] at h
    obtain ⟨rss, f₁, f₂, hseq, hrest, _⟩ := bind_val.mp h
    refine runGuards_plain hg.2 ?_ hrest
    intro y hy
    obtain ⟨pr, hpr, hy⟩ := List.mem_flatten.mp hy
    obtain ⟨r, hrm, g', hstep, _⟩ := (seq_mem hseq).2 pr hpr
    cases g with
    | case _ _ _ => simp [Guard.isCase] at hg
    | cond e expected =>
      have hb := hr r hrm
      simp only [guardStep] at hstep
      split at hstep
      · simp at hstep
      · simp at hstep; obtain ⟨rfl, _⟩ := hstep; simp at hy; simp [hy, hb]
      · split at hstep <;> simp at hstep
        · obtain ⟨rfl, _⟩ := hstep; simp at hy; simp [hy, hb]
        · obtain ⟨rfl, _⟩ := hstep; simp at hy
      · simp at hstep; obtain ⟨rfl, _⟩ := hstep; simp at hy
      · simp at hstep

namespace Engine
variable {E : Engine}

/-- What is known stays known, with the same value, in every later store. -/
theorem known_eval {s t : Store} (h : Later E s t) {b b' : Branch} (hb : Refines b b')
    {l : Locals} {e : ExprId} {v : Value} (hk : E.known s l b e = some v) (o : Option Nat) :
    eval E.lang (E.look t) E.fuel ⟨o, b'⟩ l e = .val v false := by
  have hv := Res.settled_eq.mp hk
  have hc : CtxRel true ⟨none, b⟩ ⟨o, b'⟩ := ⟨by
    cases o with
    | none => exact Or.inl rfl
    | some o => exact Or.inr ⟨rfl, rfl⟩, hb⟩
  rw [eval_keeps h.look (Nat.le_refl _) hc l e ⟨v, hv⟩, hv]

theorem known_later {s t : Store} (h : Later E s t) {b b' : Branch} (hb : Refines b b')
    {l : Locals} {e : ExprId} {v : Value} (hk : E.known s l b e = some v) :
    E.known t l b' e = some v :=
  Res.settled_eq.mpr (known_eval h hb hk none)

theorem branches_sound {s t : Store} (h : Later E s t) {rule : Rule} {ps : List Path} {f : Bool}
    (hrun : runGuards (E.evAt t rule) rule.guards [⟨[], false⟩] = .val ps f) {x : Path}
    (hx : x ∈ ps) (hw : x.waiting = false) : ∃ b ∈ E.branches s rule, Refines b x.branch := by
  simp only [branches]
  split
  · refine runGuards_sound (known := E.known s []) (ev := E.evAt t rule)
      (fun b b' i v hb hk => known_eval h hb hk _) ?_ hrun x hx hw
    intro r hr _
    simp at hr; subst hr
    exact ⟨[], by simp, .nil⟩
  · rename_i hc
    have := runGuards_plain (by simpa using hc) (by simp) hrun x hx
    exact ⟨[], by simp, by rw [this]; exact .nil⟩

theorem branches_anti {s t : Store} (h : Later E s t) {rule : Rule} :
    ∀ b' ∈ E.branches t rule, ∃ b ∈ E.branches s rule, Refines b b' := by
  simp only [branches]
  split
  · refine runBranches_anti (known := E.known s []) (known' := E.known t [])
      (fun b b' i v hb hk => known_later h hb hk) ?_
    intro b' hb'
    simp at hb'; subst hb'
    exact ⟨[], by simp, .nil⟩
  · intro b' hb'
    simp at hb'; subst hb'
    exact ⟨[], by simp, .nil⟩

end Engine
end YL
