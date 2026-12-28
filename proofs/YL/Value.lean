/-!
# Values and query keys

`Value` mirrors `SemanticValue` and `Key` mirrors `QueryKey` in
`src/semantics/queries.rs`. Syntax captures are identities here: the engine
compares and addresses them by identity too.
-/

namespace YL

inductive Atom where
  | identity (id : Nat)
  | text (value : String)
  | symbol (value : String)
  | bool (value : Bool)
  | int (value : Nat)
  deriving DecidableEq, Repr, Inhabited

inductive Value where
  | absent
  | atom (value : Atom)
  | tuple (items : List Value)
  | list (items : List Value)
  | alts (items : List Value)
  deriving Repr, Inhabited

inductive Key where
  | atom (value : Atom)
  | tuple (parts : List Key)
  deriving Repr, Inhabited

mutual
def Value.decEq : (v w : Value) → Decidable (v = w)
  | .absent, w => by cases w <;> first | exact isTrue rfl | exact isFalse (by simp)
  | .atom a, .atom b => decidable_of_iff (a = b) (by simp)
  | .tuple vs, .tuple ws => @decidable_of_iff _ (vs = ws) (by simp) (Value.decEqs vs ws)
  | .list vs, .list ws => @decidable_of_iff _ (vs = ws) (by simp) (Value.decEqs vs ws)
  | .alts vs, .alts ws => @decidable_of_iff _ (vs = ws) (by simp) (Value.decEqs vs ws)
  | .atom _, .absent | .atom _, .tuple _ | .atom _, .list _ | .atom _, .alts _
  | .tuple _, .absent | .tuple _, .atom _ | .tuple _, .list _ | .tuple _, .alts _
  | .list _, .absent | .list _, .atom _ | .list _, .tuple _ | .list _, .alts _
  | .alts _, .absent | .alts _, .atom _ | .alts _, .tuple _ | .alts _, .list _ =>
    isFalse (by simp)
def Value.decEqs : (vs ws : List Value) → Decidable (vs = ws)
  | [], [] => isTrue rfl
  | v :: vs, w :: ws =>
    @decidable_of_iff _ (v = w ∧ vs = ws) (by simp)
      (@instDecidableAnd _ _ (Value.decEq v w) (Value.decEqs vs ws))
  | [], _ :: _ | _ :: _, [] => isFalse (by simp)
end
instance : DecidableEq Value := Value.decEq

mutual
def Key.decEq : (k l : Key) → Decidable (k = l)
  | .atom a, .atom b => decidable_of_iff (a = b) (by simp)
  | .tuple ks, .tuple ls => @decidable_of_iff _ (ks = ls) (by simp) (Key.decEqs ks ls)
  | .atom _, .tuple _ | .tuple _, .atom _ => isFalse (by simp)
def Key.decEqs : (ks ls : List Key) → Decidable (ks = ls)
  | [], [] => isTrue rfl
  | k :: ks, l :: ls =>
    @decidable_of_iff _ (k = l ∧ ks = ls) (by simp)
      (@instDecidableAnd _ _ (Key.decEq k l) (Key.decEqs ks ls))
  | [], _ :: _ | _ :: _, [] => isFalse (by simp)
end
instance : DecidableEq Key := Key.decEq

/-- What a value means as a key: one key, no key at all, or a misuse. -/
inductive Addr (α : Type) where
  | key (value : α)
  | absent
  | invalid
  deriving Repr

/-- The item at a position, or absent beyond the end. -/
def Value.item (vs : List Value) (i : Nat) : Value := (vs[i]?).getD .absent

mutual
/-- `address` in the engine. -/
def Value.address : Value → Addr Key
  | .absent => .absent
  | .atom a => .key (.atom a)
  | .tuple items =>
    match Value.addresses items with
    | .key parts => .key (.tuple parts)
    | .absent => .absent
    | .invalid => .invalid
  | .list _ => .invalid
  | .alts _ => .invalid
def Value.addresses : List Value → Addr (List Key)
  | [] => .key []
  | v :: vs =>
    match v.address with
    | .absent => .absent
    | .invalid => .invalid
    | .key part =>
      match Value.addresses vs with
      | .key parts => .key (part :: parts)
      | .absent => .absent
      | .invalid => .invalid
end

mutual
/-- The value that addresses a given key. -/
def Key.value : Key → Value
  | .atom a => .atom a
  | .tuple parts => .tuple (Key.values parts)
def Key.values : List Key → List Value
  | [] => []
  | k :: ks => k.value :: Key.values ks
end

mutual
theorem Key.address_value : ∀ k : Key, k.value.address = .key k
  | .atom a => by simp [Key.value, Value.address]
  | .tuple parts => by simp [Key.value, Value.address, Key.addresses_values parts]
theorem Key.addresses_values : ∀ ks : List Key, Value.addresses (Key.values ks) = .key ks
  | [] => by simp [Key.values, Value.addresses]
  | k :: ks => by
    simp [Key.values, Value.addresses, Key.address_value k, Key.addresses_values ks]
end

theorem Value.address_tuple {items : List Value} {k : Key}
    (h : (Value.tuple items).address = .key k) :
    ∃ parts, k = .tuple parts ∧ Value.addresses items = .key parts := by
  simp only [Value.address] at h
  split at h <;> simp_all

theorem Value.addresses_cons {v : Value} {vs : List Value} {ks : List Key}
    (h : Value.addresses (v :: vs) = .key ks) :
    ∃ k rest, ks = k :: rest ∧ v.address = .key k ∧ Value.addresses vs = .key rest := by
  simp only [Value.addresses] at h
  split at h <;> try simp at h
  rename_i part hp
  split at h <;> simp at h
  rename_i parts hps
  exact ⟨part, parts, h.symm, hp, hps⟩

theorem Value.addresses_get {vs : List Value} {ks : List Key} (h : Value.addresses vs = .key ks)
    {i : Nat} {v : Value} (hv : vs[i]? = some v) : ∃ k, ks[i]? = some k ∧ v.address = .key k := by
  induction vs generalizing ks i with
  | nil => simp at hv
  | cons w vs ih =>
    obtain ⟨k, rest, rfl, hk, hrest⟩ := Value.addresses_cons h
    cases i with
    | zero => simp at hv; subst hv; exact ⟨k, by simp, hk⟩
    | succ i => simpa using ih hrest (by simpa using hv)

end YL
