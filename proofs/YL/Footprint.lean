import YL.Branches

/-!
# Footprints cover every later write

A footprint decides which rules a lookup waits for. If it missed a key the rule
writes later, a missing answer would count as final too early.

`footprint_covers`: the footprint computed now accepts every key the rule writes
now or against any store reached later. `footprint_anti`: footprints computed
later accept no new keys. Both hold for every analysis depth.
-/

namespace YL
open Res Pat

/-- What the analysis may assume about how stores follow each other: later
stores know more, and whatever a rule wrote there was written against a store on
the way. -/
structure Reaching (E : Engine) (R : Store → Store → Prop) : Prop where
  later : ∀ {s t}, R s t → Later E s t
  origin : ∀ {s t}, R s t → ∀ p, t.state p = s.state p ∨ ∃ r, R s r ∧ t.state p = E.evalRule r p

/-! ## Keys -/

/-- The parts of a tuple key with the values they come from. -/
inductive Parts (F : ExprId → Res Value) : List ExprId → List Value → List Key → Prop
  | nil : Parts F [] [] []
  | cons {i : ExprId} {v : Value} {f : Bool} {k : Key} {is : List ExprId} {vs : List Value}
    {ks : List Key} : F i = .val v f → v.address = .key k → Parts F is vs ks →
      Parts F (i :: is) (v :: vs) (k :: ks)

theorem keyParts_waiting : ∀ {rs : List (Res Value)} {vs : List Value} {f : Bool},
    keyParts rs true ≠ .val (some vs) f
  | [], vs, f => by simp [keyParts]
  | .blocked :: rs, vs, f => by simpa only [keyParts] using keyParts_waiting
  | .error :: rs, vs, f => by simp [keyParts]
  | .val v g :: rs, vs, f => by
    simp only [keyParts]
    split
    · simp
    · simp
    · intro h
      obtain ⟨g', h, _⟩ := mark_val.mp h
      obtain ⟨o, h, ho⟩ := map_val.mp h
      cases o with
      | none => simp at ho
      | some o => exact keyParts_waiting h

theorem keyParts_some {F : ExprId → Res Value} : ∀ {is : List ExprId} {vs : List Value} {f : Bool},
    keyParts (is.map F) false = .val (some vs) f → ∃ ks, Parts F is vs ks
  | [], vs, f, h => by simp [keyParts] at h; obtain ⟨rfl, _⟩ := h; exact ⟨[], .nil⟩
  | i :: is, vs, f, h => by
    simp only [List.map_cons] at h
    cases hi : F i with
    | blocked => rw [hi] at h; exact absurd h keyParts_waiting
    | error => rw [hi] at h; simp [keyParts] at h
    | val v g =>
      rw [hi] at h
      simp only [keyParts] at h
      split at h
      · simp at h
      · simp at h
      · rename_i k hk
        obtain ⟨g', h, _⟩ := mark_val.mp h
        obtain ⟨o, hrest, ho⟩ := map_val.mp h
        cases o with
        | none => simp at ho
        | some o =>
          simp at ho; subst ho
          obtain ⟨ks, hp⟩ := keyParts_some hrest
          exact ⟨k :: ks, .cons hi hk hp⟩

theorem Parts.addresses {F : ExprId → Res Value} {is : List ExprId} {vs : List Value}
    {ks : List Key} (h : Parts F is vs ks) : Value.addresses vs = .key ks := by
  induction h with
  | nil => simp [Value.addresses]
  | cons _ hk _ ih => simp [Value.addresses, hk, ih]

/-- A key value from a tuple expression: its parts, each of them a key. -/
theorem evalKey_tuple {node : ExprId → Node} {nar : ExprId → Bool} {ev : ExprId → Res Value}
    {d : Nat} {e : ExprId} {parts : List ExprId} (hn : node e = .tuple parts) (hc : nar e = false)
    {v : Value} {f : Bool} {k : Key} (h : evalKey node nar ev (d + 1) e = .val v f)
    (hk : v.address = .key k) :
    ∃ vs ks, k = .tuple ks ∧ Parts (evalKey node nar ev d) parts vs ks := by
  simp only [evalKey, hn, hc] at h
  obtain ⟨o, hparts, rfl⟩ := map_val.mp h
  cases o with
  | none => simp [tupleOrAbsent, Value.address] at hk
  | some vs =>
    obtain ⟨ks, hp⟩ := keyParts_some hparts
    refine ⟨vs, ks, ?_, hp⟩
    simp only [tupleOrAbsent, Value.address, hp.addresses] at hk
    simpa using hk.symm

theorem eval_det {lang : Lang} {look : Look} {n n' : Nat} {c : Ctx} {l : Locals} {e : ExprId}
    {v w : Value} {f g : Bool} (h : eval lang look n c l e = .val v f)
    (h' : eval lang look n' c l e = .val w g) : v = w := by
  have h1 := eval_fuel (Nat.le_max_left n n') h
  have h2 := eval_fuel (Nat.le_max_right n n') h'
  rw [h1] at h2; simp at h2; exact h2.1

theorem eval_open {lang : Lang} {look : Look} {n : Nat} {c : Ctx} {l : Locals} {e : ExprId}
    {parts : List ExprId} (hn : lang.node e = .tuple parts) (hc : entry c.branch e = none)
    {v : Value} {f : Bool} (h : eval lang look n c l e = .val v f) :
    ∃ m vs, n = m + 1 ∧ v = .tuple vs ∧ Res.seq (parts.map (eval lang look m c l)) = .val vs f := by
  cases n with
  | zero => simp [eval] at h
  | succ m =>
    simp only [eval, hc, hn] at h
    obtain ⟨vs, hs, rfl⟩ := map_val.mp h
    exact ⟨m, vs, rfl, rfl, hs⟩

/-- Evaluated as a value or as a key, an expression addresses the same key. -/
theorem evalKey_address {lang : Lang} {look : Look} {n : Nat} {c : Ctx} {l : Locals} :
    ∀ {d : Nat} {e : ExprId} {v : Value} {f : Bool} {k : Key},
      evalKey lang.node (fun e => (entry c.branch e).isSome) (eval lang look n c l) d e = .val v f →
        v.address = .key k → ∀ {m : Nat} {w : Value} {g : Bool},
          eval lang look m c l e = .val w g → w.address = .key k
  | 0, _, _, _, _, h, _, _, _, _, _ => by simp [evalKey] at h
  | d + 1, e, v, f, k, h, hk, m, w, g, hw => by
    by_cases ht : (∃ parts, lang.node e = .tuple parts) ∧ (entry c.branch e).isSome = false
    · obtain ⟨⟨parts, hn⟩, hc⟩ := ht
      obtain ⟨vs, ks, rfl, hp⟩ := evalKey_tuple hn hc h hk
      obtain ⟨m, ws, rfl, rfl, hs⟩ := eval_open hn (by simpa using hc) hw
      suffices Value.addresses ws = .key ks by simp [Value.address, this]
      clear hn hc h hk hw v
      induction hp generalizing ws g with
      | nil => simp [Res.seq] at hs; simp [hs.1, Value.addresses]
      | cons hi hki _ ih =>
        simp only [List.map_cons, Res.seq] at hs
        obtain ⟨w, f₁, f₂, hw, hrest, _⟩ := bind_val.mp hs
        obtain ⟨ws, hws, rfl⟩ := map_val.mp hrest
        simp [Value.addresses, evalKey_address hi hki hw, ih _ _ hws]
    · have : evalKey lang.node (fun e => (entry c.branch e).isSome) (eval lang look n c l)
          (d + 1) e = eval lang look n c l e := by
        simp only [evalKey]
        split
        · rename_i parts hn hc; exact absurd ⟨⟨parts, hn⟩, hc⟩ ht
        · rfl
      rw [this] at h
      rw [← eval_det h hw]; exact hk

/-! ## Patterns -/

mutual
theorem accepts_covers : ∀ {p : Pat} {k : Key}, p.accepts k = true → covers p k.value
  | any, _, _ => by simp [covers]
  | exact k', k, h => by
    simp only [accepts, decide_eq_true_eq] at h; subst h
    exact Or.inr (Key.address_value _)
  | tuple parts, .tuple keys, h => by
    simp only [accepts] at h
    exact Or.inr ⟨Key.values keys, by simp [Key.value], acceptsAll_covers h⟩
  | tuple parts, .atom _, h => by simp [accepts] at h
  | union parts, k, h => by
    simp only [accepts] at h
    exact Or.inr (acceptsAny_covers h)
  | empty, _, h => by simp [accepts] at h
theorem acceptsAll_covers : ∀ {ps : List Pat} {ks : List Key},
    acceptsAll ps ks = true → coversAll ps (Key.values ks)
  | [], [], _ => by simp [Key.values, coversAll]
  | p :: ps, k :: ks, h => by
    simp only [acceptsAll, Bool.and_eq_true] at h
    simp only [Key.values, coversAll]
    exact ⟨accepts_covers h.1, acceptsAll_covers h.2⟩
  | [], _ :: _, h => by simp [acceptsAll] at h
  | _ :: _, [], h => by simp [acceptsAll] at h
theorem acceptsAny_covers : ∀ {ps : List Pat} {k : Key},
    acceptsAny ps k = true → coversAny ps k.value
  | [], _, h => by simp [acceptsAny] at h
  | p :: ps, k, h => by
    simp only [acceptsAny, Bool.or_eq_true] at h
    simp only [coversAny]
    exact h.imp accepts_covers acceptsAny_covers
end

theorem Sub.accepts {p q : Pat} (h : Sub p q) {k : Key} (hk : p.accepts k = true) :
    q.accepts k = true := by
  have hv := Key.address_value k
  refine covers_accepts (h _ ?_) hv
  exact accepts_covers hk

theorem ofValue_absent_sub (p : Pat) : Sub (ofValue .absent) p := by
  simpa [ofValue] using empty_sub p

theorem coversAll_mono {α : Type} {f g : α → Pat} : ∀ {l : List α} {vs : List Value},
    (∀ a ∈ l, Sub (f a) (g a)) → coversAll (l.map f) vs → coversAll (l.map g) vs
  | [], [], _, _ => by simp [coversAll]
  | [], _ :: _, _, h => by simp [coversAll] at h
  | _ :: _, [], _, h => by simp [coversAll] at h
  | a :: l, v :: vs, hs, h => by
    simp only [List.map_cons, coversAll] at h ⊢
    exact ⟨hs a (by simp) v h.1, coversAll_mono (fun b hb => hs b (by simp [hb])) h.2⟩

theorem tuple_mono {α : Type} {f g : α → Pat} {l : List α} (h : ∀ a ∈ l, Sub (f a) (g a)) :
    Sub (.tuple (l.map f)) (.tuple (l.map g)) := by
  intro v hv
  simp only [covers] at hv ⊢
  rcases hv with rfl | ⟨items, rfl, hi⟩
  · simp
  · exact Or.inr ⟨items, rfl, coversAll_mono h hi⟩

/-- The pattern of a tuple value lies below item patterns that cover the items. -/
theorem ofValue_tuple_of_seq {F : ExprId → Res Value} {g : ExprId → Pat} :
    ∀ {es : List ExprId} {vs : List Value} {f : Bool}, Res.seq (es.map F) = .val vs f →
      (∀ e ∈ es, ∀ v f, F e = .val v f → Sub (ofValue v) (g e)) →
        Sub (ofValue (.tuple vs)) (.tuple (es.map g)) := by
  intro es vs f h hs
  refine (ofValue_tuple_sub vs).trans ?_
  intro v hv
  simp only [covers] at hv ⊢
  rcases hv with rfl | ⟨items, rfl, hi⟩
  · simp
  refine Or.inr ⟨items, rfl, ?_⟩
  induction es generalizing vs f items with
  | nil => simp [Res.seq] at h; obtain ⟨rfl, _⟩ := h; simpa [ofValues] using hi
  | cons e es ih =>
    simp only [List.map_cons, Res.seq] at h
    obtain ⟨w, f₁, f₂, hw, hrest, _⟩ := bind_val.mp h
    obtain ⟨ws, hws, rfl⟩ := map_val.mp hrest
    cases items with
    | nil => simp [ofValues, coversAll] at hi
    | cons i items =>
      simp only [ofValues, coversAll, List.map_cons] at hi ⊢
      exact ⟨hs e (by simp) _ _ hw i hi.1,
        ih hws (fun e he => hs e (by simp [he])) items hi.2⟩

theorem ofValues_get : ∀ (vs : List Value) (i : Nat), (ofValues vs)[i]? = (vs[i]?).map ofValue
  | [], i => by simp [ofValues]
  | v :: vs, 0 => by simp [ofValues]
  | v :: vs, i + 1 => by simpa [ofValues] using ofValues_get vs i

theorem exactKeys_get : ∀ {ps : List Pat} {ks : List Key} (i : Nat), exactKeys ps = some ks →
    ps[i]? = (ks[i]?).map exact
  | [], ks, i, h => by simp [exactKeys] at h; simp [h]
  | p :: ps, ks, i, h => by
    cases p with
    | exact k =>
      simp only [exactKeys, Option.map_eq_some_iff] at h
      obtain ⟨rest, hr, rfl⟩ := h
      cases i with
      | zero => simp
      | succ i => simpa using exactKeys_get i hr
    | _ => simp [exactKeys] at h

theorem ofValue_item (vs : List Value) (i : Nat) :
    Sub (ofValue (Value.item vs i)) (atIndex (ofValue (.tuple vs)) i) := by
  cases hv : vs[i]? with
  | none => simp only [Value.item, hv, Option.getD_none]; exact ofValue_absent_sub _
  | some v =>
    have hg := ofValues_get vs i
    simp only [Value.item, hv, Option.getD_some, Option.map_some] at hg ⊢
    simp only [ofValue]
    split
    · rename_i keys hk
      rw [exactKeys_get i hk] at hg
      simp only [atIndex, hg, Option.getD_some]
      exact Sub.refl _
    · simp only [atIndex, hg, Option.getD_some]
      exact Sub.refl _

theorem seq_get {F : ExprId → Res Value} : ∀ {es : List ExprId} {vs : List Value} {f : Bool},
    Res.seq (es.map F) = .val vs f → ∀ i : Nat, (es[i]? = none ∧ vs[i]? = none) ∨
      ∃ e v g, es[i]? = some e ∧ vs[i]? = some v ∧ F e = .val v g
  | [], vs, f, h, i => by simp [Res.seq] at h; simp [h]
  | e :: es, vs, f, h, i => by
    simp only [List.map_cons, Res.seq] at h
    obtain ⟨w, f₁, f₂, hw, hrest, _⟩ := bind_val.mp h
    obtain ⟨ws, hws, rfl⟩ := map_val.mp hrest
    cases i with
    | zero => exact Or.inr ⟨e, w, f₁, by simp, by simp, hw⟩
    | succ i => simpa using seq_get hws i

theorem findLoop_val {F : Value → Res Value} : ∀ {vs : List Value} {v : Value} {f : Bool},
    findLoop F vs = .val v f → v = .absent ∨ ∃ w ∈ vs, ∃ g, F w = .val v g
  | [], v, f, h => by simp [findLoop] at h; exact Or.inl h.1.symm
  | w :: vs, v, f, h => by
    simp only [findLoop] at h
    obtain ⟨r, f₁, f₂, hr, h, _⟩ := bind_val.mp h
    split at h
    · exact (findLoop_val h).imp id fun ⟨w, hw, g, h⟩ => ⟨w, by simp [hw], g, h⟩
    · simp at h; obtain ⟨rfl, _⟩ := h; exact Or.inr ⟨w, by simp, f₁, hr⟩

/-! ## Contributions -/

namespace Engine
variable {E : Engine}

/-- Where a written value comes from: a path of its rule that does not wait. -/
theorem leaf_origin {r : Store} {p : Nat} {k : Key} {vs : List Value}
    (h : Leaf.wrote k vs ∈ (E.evalRule r p).leaves) :
    ∃ rule ps f x, E.rules[p]? = some rule ∧
      runGuards (E.evAt r rule) rule.guards [⟨[], false⟩] = .val ps f ∧ x ∈ ps ∧
      x.waiting = false ∧
      (∃ key g, E.evKeyAt r rule x.branch rule.key = .val key g ∧ key.address = .key k) ∧
      (rule.many = false → ∃ v g, vs = [v] ∧ E.evAt r rule x.branch rule.value = .val v g) := by
  simp only [evalRule] at h
  split at h
  · simp at h
  rename_i rule hrule
  split at h
  · rename_i leaves f ho
    simp only [List.mem_filterMap, id_eq, exists_eq_right] at h
    obtain ⟨ps, f₁, f₂, hrun, hseq, _⟩ := bind_val.mp ho
    obtain ⟨x, hx, g, hl, _⟩ := (seq_mem hseq).2 _ h
    refine ⟨rule, ps, f₁, x, hrule, hrun, hx, ?_⟩
    simp only [leafOf] at hl
    split at hl
    · simp at hl
    rename_i hw
    refine ⟨by simpa using hw, ?_⟩
    split at hl
    · simp at hl
    · split at hl
      · simp at hl
      · simp at hl
      · split at hl <;> simp at hl
    · rename_i key f' hkey
      split at hl
      · simp at hl
      · simp at hl
      · rename_i k' hadr
        split at hl
        · simp at hl
        · simp at hl
        · rename_i v f'' hv
          obtain ⟨g', hwr, _⟩ := mark_val.mp hl
          have hk : k' = k ∧ (rule.many = false → vs = [v]) := by
            cases hmany : rule.many with
            | false =>
              rw [hmany] at hwr
              cases v <;> simp [written] at hwr <;> exact ⟨hwr.1.1, fun _ => hwr.1.2.symm⟩
            | true =>
              rw [hmany] at hwr
              cases v <;> simp [written] at hwr
              exact ⟨hwr.1.1, by simp⟩
          obtain ⟨rfl, hvs⟩ := hk
          exact ⟨⟨key, f', hkey, hadr⟩, fun hm => ⟨v, f'', hvs hm, hv⟩⟩
  · simp at h

theorem look_get {r : Store} {o : Option Nat} {k : Key} {v : Value} {f : Bool}
    (h : E.look r .get o k = .val v f) :
    v = .absent ∨ E.assumed.lookup k = some v ∨
      ∃ p, p < E.rules.length ∧ (r.print p).accepts k = true ∧ v ∈ (r.state p).valuesAt k := by
  simp only [look] at h
  split at h
  · simp at h
  split at h
  · rename_i w hw
    simp at h; exact Or.inr (Or.inl (by rw [hw, h.1]))
  · simp only [reduceCtorEq, ite_false] at h
    split at h
    · split at h
      · simp at h; exact Or.inl h.1.symm
      · rename_i w hfound
        simp at h; obtain ⟨rfl, _⟩ := h
        have : w ∈ (E.writers r .get o k).flatMap fun p => (r.state p).valuesAt k := by
          rw [hfound]; simp
        obtain ⟨p, hp, hw⟩ := List.mem_flatMap.mp this
        have := mem_writers.mp hp
        exact Or.inr (Or.inr ⟨p, this.1, this.2.1, hw⟩)
      · simp at h
    · simp at h

theorem lookup_mem {α β : Type} [BEq α] [LawfulBEq α] {k : α} {v : β} : ∀ {l : List (α × β)},
    l.lookup k = some v → (k, v) ∈ l
  | [], h => by simp at h
  | (k', v') :: l, h => by
    simp only [List.lookup_cons] at h
    split at h
    · rename_i hk
      simp at h hk; subst h hk; simp
    · exact List.mem_cons_of_mem _ (lookup_mem h)

/-- What `Covers` and `Shrinks` say about value expressions at one depth. -/
def ValueCovered (E : Engine) (R : Store → Store → Prop) (s : Store) (value : Branch → ExprId → Pat) :
    Prop :=
  ∀ r, R s r → ∀ {b b' : Branch}, Refines b b' → ∀ {o m e v f}, m ≤ E.fuel →
    eval E.lang (E.look r) m ⟨o, b'⟩ [] e = .val v f → Sub (ofValue v) (value b e)

/-- A value found in a later store is covered by the reading rule's pattern now. -/
theorem leaf_covered {R : Store → Store → Prop} (hR : Reaching E R) {s t : Store} (h : R s t)
    {value : Branch → ExprId → Pat} (hv : ValueCovered E R s value) {key : Pat} {k : Key}
    (hk : key.accepts k = true) {p : Nat} (hp : p < E.rules.length)
    (hover : key.overlaps (s.print p) = true) {vs : List Value}
    (hl : Leaf.wrote k vs ∈ (t.state p).leaves) {v : Value} (hvs : v ∈ vs) :
    Sub (ofValue v) (E.readPat s value key) := by
  obtain ⟨rule, hrule⟩ : ∃ rule, E.rules[p]? = some rule := ⟨_, List.getElem?_eq_getElem hp⟩
  -- Everything the rule adds to the pattern is a part of the union.
  have part : ∀ q : Unit → Pat, q ∈ ((s.state p).leaves.flatMap (leafPats key) ++
      (if (s.state p).Settled then []
        else if rule.many then [fun _ => .any]
        else (E.branches s rule).map fun b _ => value b rule.value)) →
      Sub (q ()) (E.readPat s value key) := by
    intro q hq
    refine sub_unite (List.mem_append_right _ (List.mem_flatMap.mpr
      ⟨p, List.mem_range.mpr hp, ?_⟩)) (Sub.refl _)
    simp only [hrule, hover, ite_true]
    exact hq
  have here : Leaf.wrote k vs ∈ (s.state p).leaves → Sub (ofValue v) (E.readPat s value key) := by
    intro hl
    refine part (fun _ => ofValue v) (List.mem_append_left _ (List.mem_flatMap.mpr ⟨_, hl, ?_⟩))
    simp only [leafPats, hk, ite_true]
    exact List.mem_map.mpr ⟨v, hvs, rfl⟩
  by_cases hs : (s.state p).Settled
  · exact here (by rwa [(hR.later h).settled p hs] at hl)
  rcases hR.origin h p with ho | ⟨r, hr, ho⟩
  · exact here (by rwa [ho] at hl)
  rw [ho] at hl
  obtain ⟨rule', ps, f, x, hrule', hrun, hx, hw, _, hval⟩ := leaf_origin hl
  rw [hrule] at hrule'; simp at hrule'; subst hrule'
  cases hm : rule.many with
  | true =>
    refine (sub_any _).trans (part (fun _ => .any) (List.mem_append_right _ ?_))
    simp [hs, hm]
  | false =>
    obtain ⟨w, g, rfl, hev⟩ := hval hm
    simp at hvs; subst hvs
    obtain ⟨b, hb, hbx⟩ := branches_sound (hR.later hr) hrun hx hw
    refine (hv r hr hbx (Nat.le_refl _) hev).trans
      (part (fun _ => value b rule.value) (List.mem_append_right _ ?_))
    simp only [hs, hm, ite_false]
    exact List.mem_map.mpr ⟨b, hb, rfl⟩

theorem readPat_sound {R : Store → Store → Prop} (hR : Reaching E R) {s t : Store} (h : R s t)
    {value : Branch → ExprId → Pat} (hv : ValueCovered E R s value) {key : Pat} {k : Key}
    (hk : key.accepts k = true) {o : Option Nat} {v : Value} {f : Bool}
    (hl : E.look t .get o k = .val v f) : Sub (ofValue v) (E.readPat s value key) := by
  rcases look_get hl with rfl | ha | ⟨p, hp, hprint, hmem⟩
  · exact ofValue_absent_sub _
  · refine sub_unite (p := fun _ => ofValue v)
      (List.mem_append_left _ (List.mem_filterMap.mpr ⟨(k, v), lookup_mem ha, ?_⟩)) (Sub.refl _)
    simp [hk]
  · obtain ⟨vs, hl, hvs⟩ := mem_valuesAt.mp hmem
    exact leaf_covered hR h hv hk hp
      ((overlaps_iff _ _).mpr ⟨k, hk, (hR.later h).prints p k hprint⟩) hl hvs

theorem readPat_anti {R : Store → Store → Prop} (hR : Reaching E R) {s t : Store} (h : R s t)
    {value value' : Branch → ExprId → Pat} (hv : ValueCovered E R s value)
    (hvv : ∀ {b b'}, Refines b b' → ∀ e, Sub (value' b' e) (value b e)) {key key' : Pat}
    (hk : Sub key' key) : Sub (E.readPat t value' key') (E.readPat s value key) := by
  refine unite_sub fun q hq => ?_
  rcases List.mem_append.mp hq with hq | hq
  · obtain ⟨a, ha, hq⟩ := List.mem_filterMap.mp hq
    split at hq <;> simp at hq
    rename_i hacc
    subst hq
    refine sub_unite (p := fun _ => ofValue a.2)
      (List.mem_append_left _ (List.mem_filterMap.mpr ⟨a, ha, ?_⟩)) (Sub.refl _)
    simp [Sub.accepts hk hacc]
  · obtain ⟨p, hp, hq⟩ := List.mem_flatMap.mp hq
    have hp : p < E.rules.length := by simpa [ids] using hp
    split at hq
    · simp at hq
    rename_i rule hrule
    split at hq
    rotate_left
    · simp at hq
    rename_i hover
    obtain ⟨k, hk1, hk2⟩ := (overlaps_iff _ _).mp hover
    have hover' : key.overlaps (s.print p) = true :=
      (overlaps_iff _ _).mpr ⟨k, Sub.accepts hk hk1, (hR.later h).prints p k hk2⟩
    rcases List.mem_append.mp hq with hq | hq
    · obtain ⟨leaf, hl, hq⟩ := List.mem_flatMap.mp hq
      cases leaf with
      | waiting => simp [leafPats] at hq
      | wrote k' vs =>
        simp only [leafPats] at hq
        split at hq
        rotate_left
        · simp at hq
        rename_i hacc
        obtain ⟨v, hvs, rfl⟩ := List.mem_map.mp hq
        exact leaf_covered hR h hv (Sub.accepts hk hacc) hp hover' hl hvs
    · by_cases ht : (t.state p).Settled
      · simp [ht] at hq
      have hs : ¬ (s.state p).Settled := fun hs => ht (by rwa [(hR.later h).settled p hs])
      have part : ∀ q : Unit → Pat, q ∈ (if rule.many then [fun _ => .any]
          else (E.branches s rule).map fun b _ => value b rule.value) →
          Sub (q ()) (E.readPat s value key) := by
        intro q hq
        refine sub_unite (List.mem_append_right _ (List.mem_flatMap.mpr
          ⟨p, List.mem_range.mpr hp, ?_⟩)) (Sub.refl _)
        simp only [hrule, hover', ite_true, hs, ite_false]
        exact List.mem_append_right _ hq
      simp only [ht, ite_false] at hq
      cases hm : rule.many with
      | true =>
        simp [hm] at hq; subst hq
        exact part (fun _ => .any) (by simp [hm])
      | false =>
        simp only [hm, Bool.false_eq_true, ite_false] at hq
        obtain ⟨b', hb', rfl⟩ := List.mem_map.mp hq
        obtain ⟨b, hb, hbb⟩ := branches_anti (hR.later h) b' hb'
        refine (hvv hbb _).trans (part (fun _ => value b rule.value) ?_)
        simp only [hm, Bool.false_eq_true, ite_false]
        exact List.mem_map.mpr ⟨b, hb, rfl⟩

/-! ## Expressions -/

/-- The pattern of an expression covers every value it has in a later store. -/
def Covers (E : Engine) (s r : Store) (D : Nat) : Prop :=
  ∀ {b b' : Branch}, Refines b b' → ∀ {l o m e v f}, m ≤ E.fuel →
    eval E.lang (E.look r) m ⟨o, b'⟩ l e = .val v f → Sub (ofValue v) (E.absExpr s D b l e)

/-- The pattern of an expression accepts every key it addresses in a later store. -/
def CoversKey (E : Engine) (s r : Store) (D : Nat) : Prop :=
  ∀ {b b' : Branch}, Refines b b' → ∀ {l o m d e v f k}, m ≤ E.fuel →
    evalKey E.lang.node (fun e => (entry b' e).isSome) (eval E.lang (E.look r) m ⟨o, b'⟩ l) d e =
      .val v f → v.address = .key k → (E.absExpr s D b l e).accepts k = true

/-- Patterns computed later cover no more than those computed now. -/
def Shrinks (E : Engine) (s t : Store) (D : Nat) : Prop :=
  ∀ {b b' : Branch}, Refines b b' → ∀ l e, Sub (E.absExpr t D b' l e) (E.absExpr s D b l e)

theorem entry_none {b b' : Branch} (h : Refines b b') {e : ExprId} (he : entry b e = none) :
    entry b' e = none := by
  rcases h.entry e with h | ⟨_, h, _⟩
  · rw [← h, he]
  · rw [he] at h; simp at h

theorem absExpr_any {s : Store} {d : Nat} {b : Branch} {l : Locals} {e : ExprId}
    (h : entry b e = some none) : E.absExpr s (d + 1) b l e = .any := by
  simp only [absExpr, h]

theorem absExpr_known {s : Store} {d : Nat} {b : Branch} {l : Locals} {e : ExprId} {v : Value}
    (h : E.known s l b e = some v) : E.absExpr s (d + 1) b l e = ofValue v := by
  have he : entry b e ≠ some none := by
    intro he
    simp only [known] at h
    cases hf : E.fuel with
    | zero => simp [hf, eval, Res.settled] at h
    | succ n => simp [hf, eval, he, Res.settled] at h
  simp only [absExpr, h]

theorem covers_step {R : Store → Store → Prop} (hR : Reaching E R) {s r : Store} (h : R s r)
    {D : Nat} (hv : ∀ r, R s r → E.Covers s r D) (hk : E.CoversKey s r D) :
    E.Covers s r (D + 1) := by
  intro b b' hb l o m e v f hm hev
  by_cases hopen : entry b e = some none
  · rw [absExpr_any hopen]; exact sub_any _
  cases hkn : E.known s l b e with
  | some w =>
    rw [absExpr_known hkn, eval_det hev (known_eval (hR.later h) hb hkn o)]
    exact Sub.refl _
  | none =>
  cases he : entry b e with
  | some u =>
    cases u with
    | none => exact absurd he hopen
    | some u => simp only [absExpr, he, hkn]; exact sub_any _
  | none =>
  have he' := entry_none hb he
  cases m with
  | zero => simp [eval] at hev
  | succ m =>
  have hm' : m ≤ E.fuel := by omega
  simp only [eval, he'] at hev
  simp only [absExpr, he, hkn]
  cases hn : E.lang.node e <;> simp only [hn] at hev ⊢ <;> try exact sub_any _
  case alias e' => exact hv r h hb hm' hev
  case binding o' e' => exact hv r h hb hm' hev
  case tuple es =>
    obtain ⟨vs, hs, rfl⟩ := map_val.mp hev
    exact ofValue_tuple_of_seq hs fun e _ v f he => hv r h hb hm' he
  case index e' i =>
    obtain ⟨v₀, f₁, f₂, h₀, hi, _⟩ := bind_val.mp hev
    -- Selecting an element of a written-out sequence evaluates that element.
    have element : ∀ {es : List ExprId} {vs : List Value} {m' : Nat} {g : Bool}, m' ≤ E.fuel →
        Res.seq (es.map (eval E.lang (E.look r) m' ⟨o, b'⟩ l)) = .val vs g →
          Sub (ofValue (Value.item vs i)) (((es[i]?).map (E.absExpr s D b l)).getD .empty) := by
      intro es vs m' g hm' hs
      rcases seq_get hs i with ⟨h1, h2⟩ | ⟨e, v, g, h1, h2, hv'⟩
      · simp only [Value.item, h2, Option.getD_none]; exact ofValue_absent_sub _
      · simp only [Value.item, h1, h2, Option.getD_some, Option.map_some]
        exact hv r h hb hm' hv'
    have whole : Sub (ofValue v) (atIndex (E.absExpr s D b l e') i) := by
      have hc := hv r h hb hm' h₀
      split at hi <;> simp at hi
      · obtain ⟨rfl, _⟩ := hi
        exact (ofValue_item _ i).trans (atIndex_mono i hc)
      · obtain ⟨rfl, _⟩ := hi
        have := atIndex_mono i hc
        simp only [ofValue, atIndex] at this
        exact (sub_any _).trans this
      · obtain ⟨rfl, _⟩ := hi; exact ofValue_absent_sub _
    split
    · rename_i es hne hent
      have hent' : entry b' e' = none := entry_none hb (by simpa using hent)
      obtain ⟨m', vs, rfl, rfl, hs⟩ := eval_open hne hent' h₀
      simp at hi; obtain ⟨rfl, _⟩ := hi
      exact element (by omega) hs
    · rename_i es hne hent
      have hent' : entry b' e' = none := entry_none hb (by simpa using hent)
      cases m with
      | zero => simp [eval] at h₀
      | succ m' =>
        simp only [eval, hent', hne] at h₀
        obtain ⟨vs, hs, rfl⟩ := map_val.mp h₀
        simp at hi; obtain ⟨rfl, _⟩ := hi
        exact element (by omega) hs
    · exact whole
  case read kind k =>
    cases kind <;> try exact sub_any _
    obtain ⟨v₀, f₁, f₂, h₀, hl, _⟩ := bind_val.mp hev
    split at hl
    · rename_i key hadr
      exact readPat_sound hR h (fun r hr _ _ hb _ _ _ _ _ hm he => hv r hr hb hm he)
        (hk hb hm' h₀ hadr) hl
    · simp at hl; obtain ⟨rfl, _⟩ := hl; exact ofValue_absent_sub _
    · simp at hl
  case find xs x body =>
    split
    · rename_i vs hxs
      obtain ⟨v₀, f₁, f₂, h₀, hl, _⟩ := bind_val.mp hev
      have := eval_det h₀ (known_eval (hR.later h) hb hxs o)
      subst this
      simp only at hl
      rcases findLoop_val hl with rfl | ⟨w, hw, g, hw'⟩
      · exact ofValue_absent_sub _
      · exact sub_unite (List.mem_map.mpr ⟨w, hw, rfl⟩) (hv r h hb hm' hw')
    · exact sub_any _

theorem coversKey_step {R : Store → Store → Prop} (hR : Reaching E R) {s r : Store} (h : R s r)
    {D : Nat} (hk : E.CoversKey s r D) (hv : E.Covers s r (D + 1)) :
    E.CoversKey s r (D + 1) := by
  intro b b' hb l o m d e v f k hm hev hadr
  by_cases ht : (∃ parts, E.lang.node e = .tuple parts) ∧ (entry b' e).isSome = false
  · obtain ⟨⟨parts, hn⟩, hc⟩ := ht
    by_cases hopen : entry b e = some none
    · rw [absExpr_any hopen]; simp [accepts]
    cases hkn : E.known s l b e with
    | some w =>
      rw [absExpr_known hkn]
      exact covers_accepts (covers_ofValue w)
        (evalKey_address hev hadr (known_eval (hR.later h) hb hkn o))
    | none =>
    have he : entry b e = none := by
      rcases hb.entry e with h | ⟨_, h, _⟩
      · rw [h]; simpa using hc
      · exact absurd h hopen
    cases d with
    | zero => simp [evalKey] at hev
    | succ d =>
      obtain ⟨vs, ks, rfl, hp⟩ := evalKey_tuple hn hc hev hadr
      simp only [absExpr, he, hkn, hn, accepts]
      clear hn hev hadr hkn he
      induction hp with
      | nil => simp [acceptsAll]
      | cons hi hki _ ih => simp [acceptsAll, hk hb hm hi hki, ih]
  · cases d with
    | zero => simp [evalKey] at hev
    | succ d =>
      have : evalKey E.lang.node (fun e => (entry b' e).isSome)
          (eval E.lang (E.look r) m ⟨o, b'⟩ l) (d + 1) e =
          eval E.lang (E.look r) m ⟨o, b'⟩ l e := by
        simp only [evalKey]
        split
        · rename_i parts hn hc; exact absurd ⟨⟨parts, hn⟩, hc⟩ ht
        · rfl
      rw [this] at hev
      exact Sub.accepts (hv hb hm hev) (covers_accepts (covers_ofValue v) hadr)

theorem covers_all {R : Store → Store → Prop} (hR : Reaching E R) : ∀ (D : Nat) {s r : Store},
    R s r → E.Covers s r D ∧ E.CoversKey s r D
  | 0, s, r, _ => by
    constructor
    · intro b b' _ l o m e v f _ _; simp only [absExpr]; exact sub_any _
    · intro b b' _ l o m d e v f k _ _ _; simp [absExpr, accepts]
  | D + 1, s, r, h => by
    have hv : E.Covers s r (D + 1) := covers_step hR h (fun r hr => (covers_all hR D hr).1) (covers_all hR D h).2
    exact ⟨hv, coversKey_step hR h (covers_all hR D h).2 hv⟩

theorem shrinks_step {R : Store → Store → Prop} (hR : Reaching E R) {s t : Store} (h : R s t)
    {D : Nat} (hs : E.Shrinks s t D) : E.Shrinks s t (D + 1) := by
  intro b b' hb l e
  by_cases hopen : entry b e = some none
  · rw [absExpr_any hopen]; exact sub_any _
  have hent : entry b e = entry b' e := by
    rcases hb.entry e with h | ⟨_, h, _⟩
    · exact h
    · exact absurd h hopen
  cases hks : E.known s l b e with
  | some v =>
    rw [absExpr_known hks, absExpr_known (known_later (hR.later h) hb hks)]; exact Sub.refl _
  | none =>
  cases hkt : E.known t l b' e with
  | some v =>
    rw [absExpr_known hkt]
    exact (covers_all hR (D + 1) h).1 hb (Nat.le_refl _) (Res.settled_eq.mp hkt)
  | none =>
  cases he : entry b e with
  | some u =>
    cases u with
    | none => exact absurd he hopen
    | some u =>
      have : E.absExpr s (D + 1) b l e = .any := by simp only [absExpr, he, hks]
      rw [this]; exact sub_any _
  | none =>
  have he' : entry b' e = none := by rw [← hent, he]
  simp only [absExpr, he, he', hks, hkt]
  cases hn : E.lang.node e <;> try exact sub_any _
  case alias e' => exact hs hb l e'
  case binding o' e' => exact hs hb l e'
  case tuple es => exact tuple_mono fun e _ => hs hb l e
  case index e' i =>
    have element : ∀ es : List ExprId, Sub (((es[i]?).map (E.absExpr t D b' l)).getD .empty)
        (((es[i]?).map (E.absExpr s D b l)).getD .empty) := by
      intro es
      cases es[i]? with
      | none => exact Sub.refl _
      | some e => exact hs hb l e
    have hnar : (entry b' e').isSome = (entry b e').isSome := congrFun hb.narrowed e'
    dsimp only
    rw [hnar]
    split
    · exact element _
    · exact element _
    · exact atIndex_mono i (hs hb l e')
  case read kind k =>
    cases kind <;> try exact sub_any _
    exact readPat_anti hR h
      (fun r hr _ _ hb _ _ _ _ _ hm he => (covers_all hR D hr).1 hb hm he)
      (fun hb e => hs hb [] e) (hs hb l k)
  case find xs x body =>
    dsimp only
    cases hxs : E.known s l b xs with
    | none => exact sub_any _
    | some w =>
      cases w <;> try exact sub_any _
      rw [known_later (hR.later h) hb hxs]
      refine unite_sub fun q hq => ?_
      obtain ⟨w, hw, rfl⟩ := List.mem_map.mp hq
      exact sub_unite (List.mem_map.mpr ⟨w, hw, rfl⟩) (hs hb _ _)

theorem shrinks_all {R : Store → Store → Prop} (hR : Reaching E R) : ∀ (D : Nat) {s t : Store},
    R s t → E.Shrinks s t D
  | 0, s, t, _ => by intro _ l e; simp only [absExpr]; exact sub_any _
  | D + 1, s, t, h => shrinks_step hR h (shrinks_all hR D h)

/-! ## Rules -/

/-- **Footprints are complete.** The footprint of a rule accepts every key the
rule writes against the same or any later store. -/
theorem footprint_covers {R : Store → Store → Prop} (hR : Reaching E R) {s r : Store} (h : R s r)
    {p : Nat} {k : Key} {vs : List Value} (hl : Leaf.wrote k vs ∈ (E.evalRule r p).leaves) :
    (E.footprint s p).accepts k = true := by
  obtain ⟨rule, ps, f, x, hrule, hrun, hx, hw, ⟨key, g, hkey, hadr⟩, _⟩ := leaf_origin hl
  obtain ⟨b, hb, hbx⟩ := branches_sound (hR.later h) hrun hx hw
  have := (covers_all hR E.depth h).2 hbx (Nat.le_refl _) hkey hadr
  simp only [footprint, hrule]
  exact Sub.accepts (sub_unite (List.mem_map.mpr ⟨b, hb, rfl⟩) (Sub.refl _)) this

/-- **Footprints only shrink.** -/
theorem footprint_anti {R : Store → Store → Prop} (hR : Reaching E R) {s t : Store} (h : R s t)
    (p : Nat) : Sub (E.footprint t p) (E.footprint s p) := by
  simp only [footprint]
  split
  · exact Sub.refl _
  · refine unite_sub fun q hq => ?_
    obtain ⟨b', hb', rfl⟩ := List.mem_map.mp hq
    obtain ⟨b, hb, hbb⟩ := branches_anti (hR.later h) b' hb'
    exact sub_unite (List.mem_map.mpr ⟨b, hb, rfl⟩) (shrinks_all hR E.depth h hbb [] _)

end Engine
end YL
