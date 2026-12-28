import YL.Value

/-!
# Key patterns

A producer's *footprint* is a pattern of the keys it can still write. `covers p v`
says that pattern `p` accounts for the value `v`, as a whole key and for each
position of a tuple; an absent value never becomes a key, so every pattern
accounts for it.
-/

namespace YL

inductive Pat where
  | any
  | exact (key : Key)
  | tuple (parts : List Pat)
  | union (parts : List Pat)
  | empty
  deriving Repr, Inhabited

mutual
def Pat.decEq : (p q : Pat) → Decidable (p = q)
  | .any, q => by cases q <;> first | exact isTrue rfl | exact isFalse (by simp)
  | .empty, q => by cases q <;> first | exact isTrue rfl | exact isFalse (by simp)
  | .exact k, .exact l => decidable_of_iff (k = l) (by simp)
  | .tuple ps, .tuple qs => @decidable_of_iff _ (ps = qs) (by simp) (Pat.decEqs ps qs)
  | .union ps, .union qs => @decidable_of_iff _ (ps = qs) (by simp) (Pat.decEqs ps qs)
  | .exact _, .any | .exact _, .tuple _ | .exact _, .union _ | .exact _, .empty
  | .tuple _, .any | .tuple _, .exact _ | .tuple _, .union _ | .tuple _, .empty
  | .union _, .any | .union _, .exact _ | .union _, .tuple _ | .union _, .empty =>
    isFalse (by simp)
def Pat.decEqs : (ps qs : List Pat) → Decidable (ps = qs)
  | [], [] => isTrue rfl
  | p :: ps, q :: qs =>
    @decidable_of_iff _ (p = q ∧ ps = qs) (by simp)
      (@instDecidableAnd _ _ (Pat.decEq p q) (Pat.decEqs ps qs))
  | [], _ :: _ | _ :: _, [] => isFalse (by simp)
end
instance : DecidableEq Pat := Pat.decEq

namespace Pat

mutual
/-- `Pattern::matches`. -/
def accepts : Pat → Key → Bool
  | any, _ => true
  | exact k, key => decide (k = key)
  | tuple parts, .tuple keys => acceptsAll parts keys
  | tuple _, .atom _ => false
  | union parts, key => acceptsAny parts key
  | empty, _ => false
def acceptsAll : List Pat → List Key → Bool
  | [], [] => true
  | p :: ps, k :: ks => accepts p k && acceptsAll ps ks
  | _, _ => false
def acceptsAny : List Pat → Key → Bool
  | [], _ => false
  | p :: ps, k => accepts p k || acceptsAny ps k
end

mutual
def covers : Pat → Value → Prop
  | any, _ => True
  | exact k, v => v = .absent ∨ v.address = .key k
  | tuple parts, v => v = .absent ∨ ∃ items, v = .tuple items ∧ coversAll parts items
  | union parts, v => v = .absent ∨ coversAny parts v
  | empty, v => v = .absent
def coversAll : List Pat → List Value → Prop
  | [], [] => True
  | p :: ps, v :: vs => covers p v ∧ coversAll ps vs
  | _, _ => False
def coversAny : List Pat → Value → Prop
  | [], _ => False
  | p :: ps, v => covers p v ∨ coversAny ps v
end

theorem acceptsAny_iff {ps : List Pat} {k : Key} :
    acceptsAny ps k = true ↔ ∃ p ∈ ps, accepts p k = true := by
  induction ps with
  | nil => simp [acceptsAny]
  | cons p ps ih => simp [acceptsAny, ih]

theorem coversAny_iff {ps : List Pat} {v : Value} :
    coversAny ps v ↔ ∃ p ∈ ps, covers p v := by
  induction ps with
  | nil => simp [coversAny]
  | cons p ps ih => simp [coversAny, ih]

@[simp] theorem covers_absent (p : Pat) : covers p .absent := by
  cases p <;> simp [covers]

mutual
/-- A pattern that accounts for a value matches the key the value addresses. -/
theorem covers_accepts : ∀ {p : Pat} {v : Value} {k : Key},
    covers p v → v.address = .key k → accepts p k = true
  | any, _, _, _, _ => by simp [accepts]
  | exact k', v, k, hc, ha => by
    simp only [covers] at hc
    rcases hc with rfl | h
    · simp [Value.address] at ha
    · rw [h] at ha; simp at ha; simp [accepts, ha]
  | tuple parts, v, k, hc, ha => by
    simp only [covers] at hc
    rcases hc with rfl | ⟨items, rfl, h⟩
    · simp [Value.address] at ha
    · obtain ⟨keys, rfl, hk⟩ := Value.address_tuple ha
      simpa [accepts] using coversAll_accepts h hk
  | union parts, v, k, hc, ha => by
    simp only [covers] at hc
    rcases hc with rfl | h
    · simp [Value.address] at ha
    · simpa [accepts] using coversAny_accepts h ha
  | empty, v, k, hc, ha => by
    simp only [covers] at hc
    subst hc; simp [Value.address] at ha
theorem coversAll_accepts : ∀ {ps : List Pat} {vs : List Value} {ks : List Key},
    coversAll ps vs → Value.addresses vs = .key ks → acceptsAll ps ks = true
  | [], [], ks, _, ha => by simp [Value.addresses] at ha; subst ha; simp [acceptsAll]
  | p :: ps, v :: vs, ks, hc, ha => by
    obtain ⟨k, rest, rfl, hk, hrest⟩ := Value.addresses_cons ha
    simp only [coversAll] at hc
    simp [acceptsAll, covers_accepts hc.1 hk, coversAll_accepts hc.2 hrest]
  | [], _ :: _, _, hc, _ => by simp [coversAll] at hc
  | _ :: _, [], _, hc, _ => by simp [coversAll] at hc
theorem coversAny_accepts : ∀ {ps : List Pat} {v : Value} {k : Key},
    coversAny ps v → v.address = .key k → acceptsAny ps k = true
  | [], _, _, hc, _ => by simp [coversAny] at hc
  | p :: ps, v, k, hc, ha => by
    simp only [coversAny] at hc
    rcases hc with h | h
    · simp [acceptsAny, covers_accepts h ha]
    · simp [acceptsAny, coversAny_accepts h ha]
end

/-! ## The pattern of a known value -/

def exactKeys : List Pat → Option (List Key)
  | [] => some []
  | exact k :: ps => (exactKeys ps).map (k :: ·)
  | _ :: _ => none

mutual
/-- `Pattern::of_value`. -/
def ofValue : Value → Pat
  | .absent => empty
  | .atom a => exact (.atom a)
  | .tuple items =>
    match exactKeys (ofValues items) with
    | some keys => exact (.tuple keys)
    | none => tuple (ofValues items)
  | .list _ => any
  | .alts _ => any
def ofValues : List Value → List Pat
  | [] => []
  | v :: vs => ofValue v :: ofValues vs
end

/-- Everything one pattern accounts for, the other accounts for as well. -/
def Sub (p q : Pat) : Prop := ∀ v, covers p v → covers q v

theorem Sub.refl (p : Pat) : Sub p p := fun _ h => h
theorem Sub.trans {p q r : Pat} (h : Sub p q) (h' : Sub q r) : Sub p r := fun v hv => h' v (h v hv)
theorem sub_any (p : Pat) : Sub p any := fun _ _ => by simp [covers]
theorem empty_sub (p : Pat) : Sub empty p := fun v h => by
  simp only [covers] at h; subst h; simp

theorem ofValues_exact : ∀ {vs : List Value} {ks : List Key},
    exactKeys (ofValues vs) = some ks →
    (∀ v ∈ vs, ∀ k, ofValue v = exact k → v.address = .key k) → Value.addresses vs = .key ks
  | [], ks, h, _ => by simp [ofValues, exactKeys] at h; subst h; simp [Value.addresses]
  | v :: vs, ks, h, hv => by
    simp only [ofValues] at h
    cases hp : ofValue v with
    | exact k =>
      rw [hp] at h
      simp only [exactKeys, Option.map_eq_some_iff] at h
      obtain ⟨rest, hr, rfl⟩ := h
      simp [Value.addresses, hv v (by simp) k hp,
        ofValues_exact hr (fun w hw => hv w (by simp [hw]))]
    | any => rw [hp] at h; simp [exactKeys] at h
    | empty => rw [hp] at h; simp [exactKeys] at h
    | tuple _ => rw [hp] at h; simp [exactKeys] at h
    | union _ => rw [hp] at h; simp [exactKeys] at h

mutual
theorem ofValue_exact : ∀ {v : Value} {k : Key}, ofValue v = exact k → v.address = .key k
  | .absent, _, h => by simp [ofValue] at h
  | .atom a, k, h => by simp [ofValue] at h; subst h; simp [Value.address]
  | .tuple items, k, h => by
    simp only [ofValue] at h
    split at h
    · rename_i keys hk
      simp at h; subst h
      simp [Value.address, ofValues_exact hk (ofValues_exact' items)]
    · simp at h
  | .list _, _, h => by simp [ofValue] at h
  | .alts _, _, h => by simp [ofValue] at h
theorem ofValues_exact' : ∀ (vs : List Value), ∀ v ∈ vs, ∀ k, ofValue v = exact k → v.address = .key k
  | [] => by simp
  | w :: ws => by
    have head := fun k => @ofValue_exact w k
    have rest := ofValues_exact' ws
    intro v h k hk
    rcases List.mem_cons.mp h with rfl | h
    · exact head k hk
    · exact rest v h k hk
end

mutual
theorem covers_ofValue : ∀ v : Value, covers (ofValue v) v
  | .absent => by simp
  | .atom a => by simp [ofValue, covers, Value.address]
  | .tuple items => by
    simp only [ofValue]
    split
    · rename_i keys hk
      exact Or.inr (by simp [Value.address, ofValues_exact hk (ofValues_exact' items)])
    · exact Or.inr ⟨items, rfl, coversAll_ofValues items⟩
  | .list _ => by simp [ofValue, covers]
  | .alts _ => by simp [ofValue, covers]
theorem coversAll_ofValues : ∀ vs : List Value, coversAll (ofValues vs) vs
  | [] => by simp [ofValues, coversAll]
  | v :: vs => by simp [ofValues, coversAll, covers_ofValue v, coversAll_ofValues vs]
end

/-- The pattern of a known tuple is the tuple of the patterns of its items. -/
theorem ofValue_tuple_sub (items : List Value) :
    Sub (ofValue (.tuple items)) (tuple (ofValues items)) := by
  intro v hv
  simp only [ofValue] at hv
  split at hv
  · rename_i keys hk
    simp only [covers] at hv ⊢
    rcases hv with rfl | h
    · simp
    · cases v with
      | absent => simp [Value.address] at h
      | atom a => simp [Value.address] at h
      | list _ => simp [Value.address] at h
      | alts _ => simp [Value.address] at h
      | tuple vs =>
        obtain ⟨parts, hp, hvs⟩ := Value.address_tuple h
        simp at hp; subst hp
        refine Or.inr ⟨vs, rfl, ?_⟩
        clear h
        induction items generalizing keys vs with
        | nil =>
          simp [ofValues, exactKeys] at hk; subst hk
          cases vs with
          | nil => simp [ofValues, coversAll]
          | cons w ws => obtain ⟨_, _, h, _⟩ := Value.addresses_cons hvs; simp at h
        | cons i items ih =>
          simp only [ofValues] at hk ⊢
          cases hp : ofValue i with
          | exact k =>
            rw [hp] at hk
            simp only [exactKeys, Option.map_eq_some_iff] at hk
            obtain ⟨rest, hr, rfl⟩ := hk
            cases vs with
            | nil => simp [Value.addresses] at hvs
            | cons w ws =>
              obtain ⟨k', rest', h, hw, hws⟩ := Value.addresses_cons hvs
              simp at h; obtain ⟨rfl, rfl⟩ := h
              exact ⟨by simp [covers, hw], ih rest hr ws hws⟩
          | any => rw [hp] at hk; simp [exactKeys] at hk
          | empty => rw [hp] at hk; simp [exactKeys] at hk
          | tuple _ => rw [hp] at hk; simp [exactKeys] at hk
          | union _ => rw [hp] at hk; simp [exactKeys] at hk
  · exact hv

/-! ## Positions of a tuple -/

mutual
/-- `Pattern::at_index`. -/
def atIndex : Pat → Nat → Pat
  | tuple parts, i => (parts[i]?).getD empty
  | exact (.tuple keys), i => ((keys[i]?).map exact).getD empty
  | union parts, i => union (atIndexes parts i)
  | empty, _ => empty
  | any, _ => any
  | exact (.atom _), _ => any
def atIndexes : List Pat → Nat → List Pat
  | [], _ => []
  | p :: ps, i => atIndex p i :: atIndexes ps i
end

theorem coversAll_get : ∀ {ps : List Pat} {vs : List Value} {i : Nat} {v : Value},
    coversAll ps vs → vs[i]? = some v → ∃ p, ps[i]? = some p ∧ covers p v
  | [], [], _, _, _, h => by simp at h
  | p :: ps, w :: vs, 0, v, hc, h => by
    simp at h; subst h; exact ⟨p, by simp, by simp only [coversAll] at hc; exact hc.1⟩
  | p :: ps, w :: vs, i + 1, v, hc, h => by
    simp only [coversAll] at hc
    simpa using coversAll_get hc.2 (by simpa using h)
  | [], _ :: _, _, _, hc, _ => by simp [coversAll] at hc
  | _ :: _, [], _, _, hc, _ => by simp [coversAll] at hc

mutual
theorem covers_atIndex : ∀ {p : Pat} {vs : List Value} (i : Nat),
    covers p (.tuple vs) → covers (atIndex p i) (Value.item vs i)
  | any, _, _, _ => by simp [atIndex, covers]
  | exact (.atom a), _, _, _ => by simp [atIndex, covers]
  | exact (.tuple keys), vs, i, h => by
    simp only [covers] at h
    rcases h with h | h
    · simp at h
    · obtain ⟨parts, hp, hvs⟩ := Value.address_tuple h
      simp at hp; subst hp
      simp only [Value.item]
      cases hv : vs[i]? with
      | none => simp
      | some v =>
        obtain ⟨k, hk, ha⟩ := Value.addresses_get hvs hv
        simp [atIndex, hk, covers, ha]
  | tuple parts, vs, i, h => by
    simp only [covers] at h
    rcases h with h | ⟨items, h, hc⟩
    · simp at h
    · simp at h; subst h
      simp only [Value.item]
      cases hv : vs[i]? with
      | none => simp
      | some v =>
        obtain ⟨p, hp, hpv⟩ := coversAll_get hc hv
        simp [atIndex, hp, hpv]
  | union parts, vs, i, h => by
    simp only [covers] at h
    rcases h with h | h
    · simp at h
    · simp only [atIndex, covers]
      exact Or.inr (coversAny_atIndex i h)
  | empty, _, _, h => by simp [covers] at h
theorem coversAny_atIndex : ∀ {ps : List Pat} {vs : List Value} (i : Nat),
    coversAny ps (.tuple vs) → coversAny (atIndexes ps i) (Value.item vs i)
  | [], _, _, h => by simp [coversAny] at h
  | p :: ps, vs, i, h => by
    simp only [coversAny, atIndexes] at h ⊢
    rcases h with h | h
    · exact Or.inl (covers_atIndex i h)
    · exact Or.inr (coversAny_atIndex i h)
end

mutual
/-- A pattern for something that is not a tuple says nothing about positions. -/
theorem atIndex_of_opaque : ∀ {p : Pat} {w : Value} (i : Nat) (v : Value),
    ((∃ a, w = .atom a) ∨ (∃ l, w = .list l)) → covers p w → covers (atIndex p i) v
  | any, _, _, _, _, _ => by simp [atIndex, covers]
  | exact (.atom a), _, _, _, _, _ => by simp [atIndex, covers]
  | exact (.tuple keys), w, i, v, hw, h => by
    rcases hw with ⟨a, rfl⟩ | ⟨l, rfl⟩ <;> simp [covers, Value.address] at h
  | tuple parts, w, i, v, hw, h => by
    rcases hw with ⟨a, rfl⟩ | ⟨l, rfl⟩ <;> simp [covers] at h
  | union parts, w, i, v, hw, h => by
    simp only [atIndex, covers] at h ⊢
    rcases h with h | h
    · rcases hw with ⟨a, rfl⟩ | ⟨l, rfl⟩ <;> simp at h
    · exact Or.inr (atIndexes_of_opaque i v hw h)
  | empty, w, i, v, hw, h => by
    rcases hw with ⟨a, rfl⟩ | ⟨l, rfl⟩ <;> simp [covers] at h
theorem atIndexes_of_opaque : ∀ {ps : List Pat} {w : Value} (i : Nat) (v : Value),
    ((∃ a, w = .atom a) ∨ (∃ l, w = .list l)) → coversAny ps w → coversAny (atIndexes ps i) v
  | [], _, _, _, _, h => by simp [coversAny] at h
  | p :: ps, w, i, v, hw, h => by
    simp only [coversAny, atIndexes] at h ⊢
    rcases h with h | h
    · exact Or.inl (atIndex_of_opaque i v hw h)
    · exact Or.inr (atIndexes_of_opaque i v hw h)
end

theorem addresses_set : ∀ {ks : List Key} {i : Nat} {k : Key} {v : Value},
    ks[i]? = some k → v.address = .key k →
    Value.addresses ((Key.values ks).set i v) = .key ks
  | [], _, _, _, h, _ => by simp at h
  | k' :: ks, 0, k, v, h, hv => by
    simp at h; subst h
    simp [Key.values, Value.addresses, hv, Key.addresses_values]
  | k' :: ks, i + 1, k, v, h, hv => by
    simp [Key.values, Value.addresses, Key.address_value,
      addresses_set (ks := ks) (i := i) (by simpa using h) hv]

theorem values_length : ∀ ks : List Key, (Key.values ks).length = ks.length
  | [] => rfl
  | _ :: ks => by simp [Key.values, values_length ks]

theorem coversAll_single : ∀ {ps : List Pat} {i : Nat} {p : Pat} {v : Value},
    ps[i]? = some p → covers p v →
    coversAll ps ((List.replicate ps.length Value.absent).set i v)
  | [], _, _, _, h, _ => by simp at h
  | q :: ps, 0, p, v, h, hv => by
    simp at h; subst h
    refine ⟨hv, ?_⟩
    clear hv
    induction ps with
    | nil => simp [coversAll]
    | cons q ps ih => simpa [List.replicate_succ, coversAll] using ih
  | q :: ps, i + 1, p, v, h, hv => by
    simp only [List.length_cons, List.replicate_succ, List.set_cons_succ, coversAll]
    exact ⟨by simp, coversAll_single (by simpa using h) hv⟩

theorem item_set {vs : List Value} {i : Nat} {v : Value} (h : i < vs.length) :
    Value.item (vs.set i v) i = v := by
  simp [Value.item, h]

mutual
theorem atIndex_mono : ∀ {p q : Pat} (i : Nat), Sub p q → Sub (atIndex p i) (atIndex q i)
  | any, q, i, h => fun v _ =>
    atIndex_of_opaque i v (Or.inr ⟨[], rfl⟩) (h (.list []) (by simp [covers]))
  | exact (.atom a), q, i, h => fun v _ =>
    atIndex_of_opaque i v (Or.inl ⟨a, rfl⟩) (h (.atom a) (by simp [covers, Value.address]))
  | exact (.tuple keys), q, i, h => fun v hv => by
    simp only [atIndex] at hv
    cases hk : keys[i]? with
    | none => simp [hk, covers] at hv; subst hv; simp
    | some k =>
      simp only [hk, Option.map_some, Option.getD_some, covers] at hv
      rcases hv with rfl | hv
      · simp
      · have hi : i < keys.length := by
          rw [List.getElem?_eq_some_iff] at hk; exact hk.1
        have := covers_atIndex i (h (.tuple ((Key.values keys).set i v))
          (by simp [covers, Value.address, addresses_set hk hv]))
        rwa [item_set (by rw [values_length]; exact hi)] at this
  | tuple parts, q, i, h => fun v hv => by
    simp only [atIndex] at hv
    cases hp : parts[i]? with
    | none => simp [hp, covers] at hv; subst hv; simp
    | some p =>
      simp only [hp, Option.getD_some] at hv
      have hi : i < parts.length := by
        rw [List.getElem?_eq_some_iff] at hp; exact hp.1
      have := covers_atIndex i (h (.tuple ((List.replicate parts.length .absent).set i v))
        (by simp only [covers]; exact Or.inr ⟨_, rfl, coversAll_single hp hv⟩))
      rwa [item_set (by simpa using hi)] at this
  | union parts, q, i, h => fun v hv => by
    simp only [atIndex, covers] at hv
    rcases hv with rfl | hv
    · simp
    · exact atIndexes_mono i (fun w hw => h w (by simp only [covers]; exact Or.inr hw)) v hv
  | empty, q, i, _ => fun v hv => by
    simp only [atIndex, covers] at hv; subst hv; simp
theorem atIndexes_mono : ∀ {ps : List Pat} {q : Pat} (i : Nat),
    (∀ w, coversAny ps w → covers q w) → ∀ v, coversAny (atIndexes ps i) v → covers (atIndex q i) v
  | [], _, _, _, _, hv => by simp [atIndexes, coversAny] at hv
  | p :: ps, q, i, h, v, hv => by
    simp only [atIndexes, coversAny] at hv
    rcases hv with hv | hv
    · exact atIndex_mono i (fun w hw => h w (by simp only [coversAny]; exact Or.inl hw)) v hv
    · exact atIndexes_mono i (fun w hw => h w (by simp only [coversAny]; exact Or.inr hw)) v hv
end

/-! ## Overlap -/

mutual
/-- `Pattern::is_possible`. -/
def possible : Pat → Bool
  | any => true
  | exact _ => true
  | tuple parts => possibleAll parts
  | union parts => possibleAny parts
  | empty => false
def possibleAll : List Pat → Bool
  | [] => true
  | p :: ps => possible p && possibleAll ps
def possibleAny : List Pat → Bool
  | [] => false
  | p :: ps => possible p || possibleAny ps
end

mutual
theorem possible_iff : ∀ p : Pat, possible p = true ↔ ∃ k, accepts p k = true
  | any => by simp [possible, accepts]
  | exact k => by simp [possible, accepts]
  | tuple parts => by
    simp only [possible, possibleAll_iff parts]
    constructor
    · rintro ⟨ks, h⟩; exact ⟨.tuple ks, by simpa [accepts] using h⟩
    · rintro ⟨k, h⟩
      cases k with
      | atom a => simp [accepts] at h
      | tuple ks => exact ⟨ks, by simpa [accepts] using h⟩
  | union parts => by simp only [possible, accepts]; exact possibleAny_iff parts
  | empty => by simp [possible, accepts]
theorem possibleAll_iff : ∀ ps : List Pat, possibleAll ps = true ↔ ∃ ks, acceptsAll ps ks = true
  | [] => by simp only [possibleAll, true_iff]; exact ⟨[], by simp [acceptsAll]⟩
  | p :: ps => by
    simp only [possibleAll, Bool.and_eq_true, possible_iff p, possibleAll_iff ps]
    constructor
    · rintro ⟨⟨k, hk⟩, ks, hks⟩; exact ⟨k :: ks, by simp [acceptsAll, hk, hks]⟩
    · rintro ⟨ks, h⟩
      cases ks with
      | nil => simp [acceptsAll] at h
      | cons k ks => simp [acceptsAll] at h; exact ⟨⟨k, h.1⟩, ks, h.2⟩
theorem possibleAny_iff : ∀ ps : List Pat, possibleAny ps = true ↔ ∃ k, acceptsAny ps k = true
  | [] => by simp [possibleAny, acceptsAny]
  | p :: ps => by
    simp only [possibleAny, Bool.or_eq_true, possible_iff p, possibleAny_iff ps, acceptsAny]
    constructor
    · rintro (⟨k, h⟩ | ⟨k, h⟩)
      · exact ⟨k, Or.inl h⟩
      · exact ⟨k, Or.inr h⟩
    · rintro ⟨k, h | h⟩
      · exact Or.inl ⟨k, h⟩
      · exact Or.inr ⟨k, h⟩
end

mutual
/-- `Pattern::overlaps`. -/
def overlaps : Pat → Pat → Bool
  | any, q => possible q
  | exact k, q => accepts q k
  | empty, _ => false
  | union ps, q => overlapsAny ps q
  | tuple ps, q => overlapsTuple ps q
termination_by p q => (sizeOf p + sizeOf q, 0)
def overlapsAny : List Pat → Pat → Bool
  | [], _ => false
  | p :: ps, q => overlaps p q || overlapsAny ps q
termination_by ps q => (sizeOf ps + sizeOf q, 0)
def overlapsTuple : List Pat → Pat → Bool
  | ps, any => possibleAll ps
  | ps, exact (.tuple ks) => acceptsAll ps ks
  | _, exact (.atom _) => false
  | _, empty => false
  | ps, tuple qs => overlapsAll ps qs
  | ps, union qs => overlapsTupleAny ps qs
termination_by ps q => (sizeOf ps + sizeOf q, 0)
def overlapsTupleAny : List Pat → List Pat → Bool
  | _, [] => false
  | ps, q :: qs => overlapsTuple ps q || overlapsTupleAny ps qs
termination_by ps qs => (sizeOf ps + sizeOf qs, 0)
def overlapsAll : List Pat → List Pat → Bool
  | [], [] => true
  | p :: ps, q :: qs => overlaps p q && overlapsAll ps qs
  | _, _ => false
termination_by ps qs => (sizeOf ps + sizeOf qs, 0)
end

mutual
/-- The overlap test is exact: it holds if and only if one key matches both. -/
theorem overlaps_iff : ∀ p q : Pat,
    overlaps p q = true ↔ ∃ k, accepts p k = true ∧ accepts q k = true
  | any, q => by simp [overlaps, possible_iff, accepts]
  | exact k, q => by simp [overlaps, accepts]
  | empty, q => by simp [overlaps, accepts]
  | union ps, q => by simp only [overlaps, accepts]; exact overlapsAny_iff ps q
  | tuple ps, q => by
    simp only [overlaps, overlapsTuple_iff ps q]
    constructor
    · rintro ⟨ks, h, h'⟩; exact ⟨.tuple ks, by simpa [accepts] using h, h'⟩
    · rintro ⟨k, h, h'⟩
      cases k with
      | atom a => simp [accepts] at h
      | tuple ks => exact ⟨ks, by simpa [accepts] using h, h'⟩
termination_by p q => (sizeOf p + sizeOf q, 0)
theorem overlapsAny_iff : ∀ (ps : List Pat) (q : Pat),
    overlapsAny ps q = true ↔ ∃ k, acceptsAny ps k = true ∧ accepts q k = true
  | [], q => by simp [overlapsAny, acceptsAny]
  | p :: ps, q => by
    simp only [overlapsAny, Bool.or_eq_true, overlaps_iff p q, overlapsAny_iff ps q, acceptsAny]
    constructor
    · rintro (⟨k, h, h'⟩ | ⟨k, h, h'⟩)
      · exact ⟨k, Or.inl h, h'⟩
      · exact ⟨k, Or.inr h, h'⟩
    · rintro ⟨k, h | h, h'⟩
      · exact Or.inl ⟨k, h, h'⟩
      · exact Or.inr ⟨k, h, h'⟩
termination_by ps q => (sizeOf ps + sizeOf q, 0)
theorem overlapsTuple_iff : ∀ (ps : List Pat) (q : Pat),
    overlapsTuple ps q = true ↔ ∃ ks, acceptsAll ps ks = true ∧ accepts q (.tuple ks) = true
  | ps, any => by simp [overlapsTuple, possibleAll_iff, accepts]
  | ps, exact (.tuple ks) => by simp [overlapsTuple, accepts]
  | ps, exact (.atom a) => by simp [overlapsTuple, accepts]
  | ps, empty => by simp [overlapsTuple, accepts]
  | ps, tuple qs => by simp only [overlapsTuple, accepts]; exact overlapsAll_iff ps qs
  | ps, union qs => by simp only [overlapsTuple, accepts]; exact overlapsTupleAny_iff ps qs
termination_by ps q => (sizeOf ps + sizeOf q, 0)
theorem overlapsTupleAny_iff : ∀ (ps : List Pat) (qs : List Pat),
    overlapsTupleAny ps qs = true ↔
      ∃ ks, acceptsAll ps ks = true ∧ acceptsAny qs (.tuple ks) = true
  | ps, [] => by simp [overlapsTupleAny, acceptsAny]
  | ps, q :: qs => by
    simp only [overlapsTupleAny, Bool.or_eq_true, overlapsTuple_iff ps q,
      overlapsTupleAny_iff ps qs, acceptsAny]
    constructor
    · rintro (⟨k, h, h'⟩ | ⟨k, h, h'⟩)
      · exact ⟨k, h, Or.inl h'⟩
      · exact ⟨k, h, Or.inr h'⟩
    · rintro ⟨k, h, h' | h'⟩
      · exact Or.inl ⟨k, h, h'⟩
      · exact Or.inr ⟨k, h, h'⟩
termination_by ps qs => (sizeOf ps + sizeOf qs, 0)
theorem overlapsAll_iff : ∀ (ps qs : List Pat),
    overlapsAll ps qs = true ↔ ∃ ks, acceptsAll ps ks = true ∧ acceptsAll qs ks = true
  | [], [] => by
    simp only [overlapsAll, true_iff]; exact ⟨[], by simp [acceptsAll], by simp [acceptsAll]⟩
  | p :: ps, q :: qs => by
    simp only [overlapsAll, Bool.and_eq_true, overlaps_iff p q, overlapsAll_iff ps qs]
    constructor
    · rintro ⟨⟨k, h, h'⟩, ks, hs, hs'⟩
      exact ⟨k :: ks, by simp [acceptsAll, h, hs], by simp [acceptsAll, h', hs']⟩
    · rintro ⟨ks, h, h'⟩
      cases ks with
      | nil => simp [acceptsAll] at h
      | cons k ks =>
        simp only [acceptsAll, Bool.and_eq_true] at h h'
        exact ⟨⟨k, h.1, h'.1⟩, ks, h.2, h'.2⟩
  | [], q :: qs => by
    simp only [overlapsAll, Bool.false_eq_true, false_iff]
    rintro ⟨ks, h, h'⟩; cases ks <;> simp [acceptsAll] at h h'
  | p :: ps, [] => by
    simp only [overlapsAll, Bool.false_eq_true, false_iff]
    rintro ⟨ks, h, h'⟩; cases ks <;> simp [acceptsAll] at h h'
termination_by ps qs => (sizeOf ps + sizeOf qs, 0)
end

/-! ## Unions -/

theorem covers_union {ps : List Pat} {v : Value} :
    covers (union ps) v ↔ v = .absent ∨ ∃ p ∈ ps, covers p v := by
  simp only [covers, coversAny_iff]

theorem sub_union_of_mem {ps : List Pat} {p q : Pat} (hm : p ∈ ps) (h : Sub q p) :
    Sub q (union ps) := fun v hv => covers_union.mpr (Or.inr ⟨p, hm, h v hv⟩)

theorem union_sub {ps : List Pat} {q : Pat} (h : ∀ p ∈ ps, Sub p q) : Sub (union ps) q := by
  intro v hv
  rcases covers_union.mp hv with rfl | ⟨p, hm, hp⟩
  · simp
  · exact h p hm v hp

/-! `union` in the engine: `any` absorbs the others, and nothing after it is
computed. Without that a cycle of reads would cost exponential time. -/

def gather : List (Unit → Pat) → Option (List Pat)
  | [] => some []
  | p :: ps =>
    match p () with
    | any => none
    | q => (gather ps).map (q :: ·)

def unite (ps : List (Unit → Pat)) : Pat :=
  match gather ps with
  | none => any
  | some qs => union qs

theorem gather_some : ∀ {ps : List (Unit → Pat)} {qs : List Pat},
    gather ps = some qs → qs = ps.map (· ())
  | [], qs, h => by simp [gather] at h; simp [h]
  | p :: ps, qs, h => by
    simp only [gather] at h
    split at h
    · simp at h
    · obtain ⟨rest, hr, rfl⟩ := Option.map_eq_some_iff.mp h
      simp [gather_some hr]

theorem gather_none : ∀ {ps : List (Unit → Pat)}, gather ps = none → ∃ p ∈ ps, p () = any
  | [], h => by simp [gather] at h
  | p :: ps, h => by
    simp only [gather] at h
    split at h
    · exact ⟨p, by simp, by assumption⟩
    · obtain ⟨q, hq, ha⟩ := gather_none (Option.map_eq_none_iff.mp h)
      exact ⟨q, by simp [hq], ha⟩

theorem sub_unite {ps : List (Unit → Pat)} {p : Unit → Pat} {q : Pat} (hm : p ∈ ps)
    (h : Sub q (p ())) : Sub q (unite ps) := by
  simp only [unite]
  split
  · exact sub_any _
  · rename_i qs hq
    rw [gather_some hq]
    exact sub_union_of_mem (List.mem_map.mpr ⟨p, hm, rfl⟩) h

theorem unite_sub {ps : List (Unit → Pat)} {q : Pat} (h : ∀ p ∈ ps, Sub (p ()) q) :
    Sub (unite ps) q := by
  simp only [unite]
  split
  · rename_i hn
    obtain ⟨p, hp, ha⟩ := gather_none hn
    exact ha ▸ h p hp
  · rename_i qs hq
    rw [gather_some hq]
    refine union_sub fun r hr => ?_
    obtain ⟨p, hp, rfl⟩ := List.mem_map.mp hr
    exact h p hp

end Pat
end YL
