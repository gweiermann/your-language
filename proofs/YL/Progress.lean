import YL.Cache
import YL.Memo

/-!
# Only what really waits is waiting

The other theorems would also hold for an engine that never settles anything.
Here is the other direction. An evaluation in which every lookup answers for good
has a final result (`eval_decided`), so in a solution each rule that is not
settled makes a lookup that is not, and that one waits for another such rule, for
a conflict, or reads `facts` (`Solution.waits_for`). Followed from rule to rule,
that is a cycle: where there is none, everything settles (`Solution.settles`).
-/

namespace YL
open Res

/-- Final with a value that satisfies `P`, or failed; neither waiting nor approximate. -/
def Fine {α : Type} (P : α → Prop) (r : Res α) : Prop := r = .error ∨ ∃ a, r = .val a false ∧ P a

abbrev Decided {α : Type} (r : Res α) : Prop := Fine (fun _ => True) r

namespace Fine
variable {α β ι : Type} {P : α → Prop} {Q : β → Prop}

theorem error : Fine P .error := Or.inl rfl
theorem val {a : α} (h : P a) : Fine P (.val a false) := Or.inr ⟨a, rfl, h⟩

theorem mono {P' : α → Prop} {r : Res α} (h : Fine P r) (hp : ∀ a, P a → P' a) : Fine P' r := by
  rcases h with h | ⟨a, h, ha⟩
  · exact Or.inl h
  · exact Or.inr ⟨a, h, hp a ha⟩

theorem mark {r : Res α} (h : Fine P r) : Fine P (r.mark false) := by
  rcases h with rfl | ⟨a, rfl, ha⟩
  · exact error
  · exact val ha

theorem bind {r : Res α} {g : α → Res β} (h : Fine P r) (hg : ∀ a, P a → Fine Q (g a)) :
    Fine Q (r.bind g) := by
  rcases h with rfl | ⟨a, rfl, ha⟩
  · exact error
  · exact (hg a ha).mark

theorem map {r : Res α} {g : α → β} (h : Fine P r) (hg : ∀ a, P a → Q (g a)) :
    Fine Q (r.map g) := h.bind fun a ha => val (hg a ha)

theorem seq {f : ι → Res α} : ∀ {is : List ι}, (∀ i ∈ is, Fine P (f i)) →
    Fine (fun as => ∀ a ∈ as, P a) (Res.seq (is.map f))
  | [], _ => val (by simp)
  | i :: is, h => by
    simp only [List.map_cons, Res.seq]
    refine (h i (by simp)).bind fun a ha => (seq fun j hj => h j (by simp [hj])).map ?_
    intro as has b hb
    rcases List.mem_cons.mp hb with rfl | hb
    · exact ha
    · exact has b hb

end Fine

/-! ## Expressions -/

theorem strictArgs_decided : ∀ {rs : List (Res Value)}, (∀ r ∈ rs, Decided r) →
    Decided (strictArgs rs false)
  | [], _ => by simpa [strictArgs] using Fine.val trivial
  | r :: rs, h => by
    have ih := strictArgs_decided fun r hr => h r (List.mem_cons_of_mem _ hr)
    rcases h r (by simp) with rfl | ⟨v, rfl, _⟩
    · exact Fine.error
    · cases v <;> first
        | exact Fine.val trivial
        | exact (ih.map fun _ _ => trivial).mark

theorem keyParts_decided : ∀ {rs : List (Res Value)}, (∀ r ∈ rs, Decided r) →
    Decided (keyParts rs false)
  | [], _ => by simpa [keyParts] using Fine.val trivial
  | r :: rs, h => by
    have ih := keyParts_decided fun r hr => h r (List.mem_cons_of_mem _ hr)
    rcases h r (by simp) with rfl | ⟨v, rfl, _⟩
    · exact Fine.error
    · simp only [keyParts]
      cases v.address with
      | absent => exact Fine.val trivial
      | invalid => exact Fine.error
      | key k => exact (ih.map fun _ _ => trivial).mark

theorem evalKey_decided {node : ExprId → Node} {nar : ExprId → Bool} {ev : ExprId → Res Value}
    (h : ∀ e, Decided (ev e)) : ∀ (d : Nat) (e : ExprId), Decided (evalKey node nar ev d e)
  | 0, _ => Fine.error
  | d + 1, e => by
    simp only [evalKey]
    split
    · refine (keyParts_decided ?_).map fun _ _ => trivial
      intro r hr
      obtain ⟨e', _, rfl⟩ := List.mem_map.mp hr
      exact evalKey_decided h d e'
    · exact h e

theorem findLoop_decided {f : Value → Res Value} (h : ∀ v, Decided (f v)) :
    ∀ vs, Decided (findLoop f vs)
  | [] => Fine.val trivial
  | v :: vs => (h v).bind fun r _ => by
    split
    · exact findLoop_decided h vs
    · exact Fine.val trivial

theorem everyLoop_decided {f : Value → Res Value} (h : ∀ v, Decided (f v)) :
    ∀ vs, Decided (everyLoop f vs)
  | [] => Fine.val trivial
  | v :: vs => (h v).bind fun r _ => by
    split
    · exact everyLoop_decided h vs
    · exact Fine.val trivial
    · exact Fine.val trivial
    · exact Fine.error

theorem keepIf_decided {f : Value → Res Value} (h : ∀ v, Decided (f v)) (v : Value) :
    Decided (keepIf f v) := (h v).bind fun r _ => by
  split <;> first | exact Fine.val trivial | exact Fine.error

theorem rowMatches_decided {ev : ExprId → Res Value} (h : ∀ e, Decided (ev e)) :
    ∀ (ps : List (Option ExprId)) (vs : List Value), Decided (rowMatches ev ps vs)
  | [], [] => Fine.val trivial
  | none :: ps, _ :: vs => by simpa [rowMatches] using rowMatches_decided h ps vs
  | some p :: ps, v :: vs => by
    simp only [rowMatches]
    exact (h p).bind fun _ _ => (rowMatches_decided h ps vs).map fun _ _ => trivial
  | [], _ :: _ => Fine.val trivial
  | none :: _, [] => Fine.val trivial
  | some _ :: _, [] => Fine.val trivial

theorem pick_decided {ev : ExprId → Res Value} (h : ∀ e, Decided (ev e)) (values : List Value) :
    ∀ rows : List Row, Decided (pick ev values rows)
  | [] => Fine.val trivial
  | (row, target) :: rest => (rowMatches_decided h row values).bind fun hit _ => by
    split
    · exact Fine.val trivial
    · exact pick_decided h values rest

/-- No selector of the branch is open. -/
def Closed (b : Branch) : Prop := ∀ x ∈ b, x.2 ≠ none

theorem Closed.append {b b' : Branch} (h : Closed b) (h' : Closed b') : Closed (b ++ b') :=
  fun x hx => (List.mem_append.mp hx).elim (h x) (h' x)

theorem Closed.cons {e : ExprId} {v : Value} {b : Branch} (h : Closed b) :
    Closed ((e, some v) :: b) := fun x hx => by
  rcases List.mem_cons.mp hx with rfl | hx
  · simp
  · exact h x hx

theorem Closed.entry {b : Branch} (h : Closed b) (e : ExprId) : entry b e ≠ some none := by
  induction b with
  | nil => simp [YL.entry]
  | cons x b ih =>
    obtain ⟨e', v⟩ := x
    have hv := h (e', v) (by simp)
    have ih := ih fun y hy => h y (List.mem_cons_of_mem _ hy)
    simp only [YL.entry, List.lookup_cons] at ih ⊢
    split
    · simpa using hv
    · exact ih

/-- A rule evaluates its expressions at its own position, outside open branches. -/
def Ready (c : Ctx) : Prop := (∃ o, c.order = some o) ∧ Closed c.branch

theorem distribute_decided {ev : Ctx → ExprId → Res Value} (h : ∀ c e, Ready c → Decided (ev c e)) :
    ∀ (is : List ExprId) (c : Ctx), Ready c →
      Fine (fun combos => ∀ r ∈ combos, Closed r.selected) (distribute ev is c)
  | [], _, _ => Fine.val (by simp [Closed])
  | i :: is, c, hc => (h c i hc).bind fun v _ => by
    have hn : ∀ m, Closed (if v.isAlts then [(i, some m)] else []) := by
      intro m; split <;> simp [Closed]
    refine (Fine.seq (P := fun rs : List Combo => ∀ r ∈ rs, Closed r.selected) fun m _ => ?_).map ?_
    · have hm : Ready (c.extend (if v.isAlts then [(i, some m)] else [])) :=
        ⟨hc.1, (hn m).append hc.2⟩
      refine (distribute_decided h is _ hm).map fun combos hcs r hr => ?_
      obtain ⟨r', hr', rfl⟩ := List.mem_map.mp hr
      exact (hcs r' hr').append (hn m)
    · intro rss hrss r hr
      obtain ⟨rs, hrs, hr⟩ := List.mem_flatten.mp hr
      exact hrss rs hrs r hr

/-- Where every lookup and every operation answers for good, so does an evaluation. -/
theorem eval_decided {lang : Lang} {look : Look} (hl : ∀ m o k, Decided (look m (some o) k))
    (ho : ∀ f vs, Decided (lang.op f vs)) : ∀ (n : Nat) (c : Ctx) (l : Locals) (e : ExprId),
    Ready c → Decided (eval lang look n c l e)
  | 0, _, _, _, _ => Fine.error
  | n + 1, c, l, e, hc => by
    have ih := fun c l e hc => eval_decided hl ho n c l e hc
    have all : ∀ es : List ExprId, Decided (Res.seq (es.map (eval lang look n c l))) := fun es =>
      (Fine.seq fun e _ => ih c l e hc).mono fun _ _ => trivial
    simp only [eval]
    split
    · exact Fine.val trivial
    · rename_i h; exact absurd h (hc.2.entry e)
    split
    · exact Fine.val trivial
    · split
      · exact Fine.val trivial
      · exact Fine.error
    · exact ih c l _ hc
    · exact ih _ l _ ⟨⟨_, rfl⟩, hc.2⟩
    · exact (all _).map fun _ _ => trivial
    · exact (all _).map fun _ _ => trivial
    · refine (ih c l _ hc).bind fun v _ => ?_
      split <;> first | exact Fine.val trivial | exact Fine.error
    · refine (evalKey_decided (fun e => ih c l e hc) n _).bind fun v _ => ?_
      split
      · obtain ⟨o, ho⟩ := hc.1; rw [ho]; exact hl _ _ _
      · exact Fine.val trivial
      · exact Fine.error
    · refine (strictArgs_decided ?_).bind fun vs _ => ?_
      · intro r hr
        obtain ⟨e', _, rfl⟩ := List.mem_map.mp hr
        exact ih c l e' hc
      · split
        · exact Fine.val trivial
        · exact ho _ _
    · exact (all _).bind fun vs _ => ho _ _
    · refine (ih c l _ hc).bind fun v _ => ?_
      split <;> first | exact ih c l _ hc | exact Fine.val trivial | exact Fine.error
    · refine (ih c l _ hc).bind fun v _ => ?_
      split <;> first
        | exact findLoop_decided (fun v => ih c _ _ hc) _
        | exact Fine.val trivial
        | exact Fine.error
    · refine (ih c l _ hc).bind fun v _ => ?_
      split <;> first
        | exact everyLoop_decided (fun v => ih c _ _ hc) _
        | exact Fine.val trivial
        | exact Fine.error
    · refine (ih c l _ hc).bind fun v _ => ?_
      split <;> first
        | exact (Fine.seq fun v _ => ih c _ _ hc).map fun _ _ => trivial
        | exact Fine.val trivial
        | exact Fine.error
    · refine (ih c l _ hc).bind fun v _ => ?_
      split <;> first
        | exact (Fine.seq fun v _ => keepIf_decided (fun v => ih c _ _ hc) v).map fun _ _ => trivial
        | exact Fine.val trivial
        | exact Fine.error
    · refine (distribute_decided (fun c e hc => ih c l e hc) _ c hc).bind fun combos hcs => ?_
      refine (Fine.seq (P := fun _ => True) fun r hr => ?_).map fun _ _ => trivial
      have hr : Ready (c.extend r.selected) := ⟨hc.1, (hcs r hr).append hc.2⟩
      refine (pick_decided (fun e => ih _ l e hr) _ _).bind fun target _ => ?_
      split
      · exact Fine.error
      · exact ih _ l _ hr
    · refine (all _).bind fun vs _ => ih _ _ _ ⟨hc.1, ?_⟩
      exact fun x hx => hc.2 x (List.mem_filter.mp hx).1

/-! ## Rules -/

/-- What a guard hands on when nothing waits. -/
def Path.Ready (r : Path) : Prop := r.waiting = false ∧ Closed r.branch

theorem split_decided {ev : Ev} (h : ∀ b e, Closed b → Decided (ev b e)) :
    ∀ (is : List ExprId) (b : Branch), Closed b →
      Fine (fun rs => ∀ r ∈ rs, (∃ vs, allSome r.1 = some vs) ∧ Closed r.2) (split ev is b)
  | [], b, hb => Fine.val (by simpa [allSome] using hb)
  | i :: is, b, hb => by
    simp only [split]
    rcases h b i hb with hv | ⟨v, hv, _⟩ <;> simp only [hv]
    · exact Fine.error
    refine Fine.mark ((Fine.seq (P := fun rs => ∀ r ∈ rs, (∃ vs, allSome r.1 = some vs) ∧
      Closed r.2) fun m _ => (split_decided h is _ hb.cons).map ?_).map ?_)
    · intro rs hrs r hr
      obtain ⟨r', hr', rfl⟩ := List.mem_map.mp hr
      obtain ⟨⟨vs, hvs⟩, hc⟩ := hrs r' hr'
      exact ⟨⟨m :: vs, by simp [allSome, hvs]⟩, hc⟩
    · intro rss hrss r hr
      obtain ⟨rs, hrs, hr⟩ := List.mem_flatten.mp hr
      exact hrss rs hrs r hr

theorem guardStep_decided {ev : Ev} (h : ∀ b e, Closed b → Decided (ev b e)) (g : Guard)
    {r : Path} (hr : r.Ready) : Fine (fun rs => ∀ r ∈ rs, r.Ready) (guardStep ev g r) := by
  cases g with
  | cond e expected =>
    simp only [guardStep]
    rcases h r.branch e hr.2 with hv | ⟨v, hv, _⟩ <;> simp only [hv]
    · exact Fine.error
    split
    · simp_all
    · simp_all
    · rename_i heq
      simp only [Res.val.injEq] at heq
      obtain ⟨_, rfl⟩ := heq
      split
      · exact Fine.val (by simpa using hr)
      · rw [hr.1]; exact Fine.val (by simp)
    · rename_i heq
      simp only [Res.val.injEq] at heq
      obtain ⟨_, rfl⟩ := heq
      rw [hr.1]; exact Fine.val (by simp)
    · exact Fine.error
  | case inputs rows selected =>
    simp only [guardStep]
    refine (split_decided h inputs _ hr.2).bind fun combos hcs => ?_
    refine (Fine.seq (P := fun rs => ∀ r ∈ rs, r.Ready) fun combo hcombo => ?_).map ?_
    · obtain ⟨⟨vs, hvs⟩, hc⟩ := hcs combo hcombo
      simp only [caseStep, hvs]
      rcases pick_decided (fun e => h combo.2 e hc) vs rows with hp | ⟨t, hp, _⟩ <;> simp only [hp]
      · exact Fine.error
      split
      · exact Fine.val (by simpa [Path.Ready] using ⟨hr.1, hc⟩)
      · rw [hr.1]; exact Fine.val (by simp)
    · intro rss hrss r hr
      obtain ⟨rs, hrs, hr⟩ := List.mem_flatten.mp hr
      exact hrss rs hrs r hr

theorem runGuards_decided {ev : Ev} (h : ∀ b e, Closed b → Decided (ev b e)) :
    ∀ (gs : List Guard) (rs : List Path), (∀ r ∈ rs, r.Ready) →
      Fine (fun rs => ∀ r ∈ rs, r.Ready) (runGuards ev gs rs)
  | [], _, hrs => Fine.val hrs
  | g :: gs, rs, hrs => by
    refine (Fine.seq fun r hr => guardStep_decided h g (hrs r hr)).bind fun rss hrss => ?_
    refine runGuards_decided h gs _ fun r hr => ?_
    obtain ⟨rs, hrs, hr⟩ := List.mem_flatten.mp hr
    exact hrss rs hrs r hr

theorem written_decided (many : Bool) (k : Key) (v : Value) :
    Fine (· ≠ some .waiting) (written many k v) := by
  unfold written
  split <;> first | exact Fine.error | exact Fine.val (by simp)

theorem leafOf_decided {evKey ev : Ev} (hk : ∀ b e, Closed b → Decided (evKey b e))
    (h : ∀ b e, Closed b → Decided (ev b e)) (rule : Rule) {r : Path} (hr : r.Ready) :
    Fine (· ≠ some .waiting) (leafOf evKey ev rule r) := by
  simp only [leafOf, hr.1]
  rcases hk r.branch rule.key hr.2 with hkv | ⟨key, hkv, _⟩ <;> simp only [hkv]
  · exact Fine.error
  cases key.address with
  | invalid => exact Fine.error
  | absent => exact Fine.val (by simp)
  | key k =>
    rcases h r.branch rule.value hr.2 with hv | ⟨v, hv, _⟩ <;> simp only [hv]
    · exact Fine.error
    · exact (written_decided _ _ _).mark

namespace Engine
variable {E : Engine}

theorem outcomeBy_decided {look : Look} (hl : ∀ m o k, Decided (look m (some o) k))
    (ho : ∀ f vs, Decided (E.lang.op f vs)) (rule : Rule) :
    Fine (fun leaves => some Leaf.waiting ∉ leaves) (E.outcomeBy look rule) := by
  have hev : ∀ b e, Closed b → Decided (E.evBy look rule b e) :=
    fun b e hb => eval_decided hl ho _ _ _ _ ⟨⟨_, rfl⟩, hb⟩
  refine (runGuards_decided hev rule.guards _ (by simp [Path.Ready, Closed])).bind fun rs hrs => ?_
  refine (Fine.seq fun r hr => leafOf_decided (fun b e hb => ?_) hev rule (hrs r hr)).mono ?_
  · exact evalKey_decided (fun e => hev b e hb) _ e
  · exact fun leaves h hw => h _ hw rfl

/-- Why a lookup has no final answer: it asks for the facts so far, a rule that
may write the key is not settled, or two contributions conflict. -/
inductive Waits (E : Engine) (s : Store) : Read → Nat → Key → Prop
  | facts {o k} : Waits E s .facts o k
  | rule {m o k q} : q ∈ E.writers s m (some o) k → ¬ (s.state q).Settled → Waits E s m o k
  | conflict {m o k v w vs} : m = .get ∨ m = .earlier →
      ((E.writers s m (some o) k).flatMap fun p => (s.state p).valuesAt k) = v :: w :: vs →
      Waits E s m o k

theorem look_waits {s : Store} {m : Read} {o : Nat} {k : Key}
    (h : ¬ Decided (E.look s m (some o) k)) : Waits E s m o k := by
  by_cases hm : m = .facts
  · subst hm; exact .facts
  by_cases hq : ∃ q ∈ E.writers s m (some o) k, ¬ (s.state q).Settled
  · obtain ⟨q, hq, hs⟩ := hq; exact .rule hq hs
  have hq : ∀ q ∈ E.writers s m (some o) k, (s.state q).Settled :=
    fun q hq' => Decidable.byContradiction fun hs => hq ⟨q, hq', hs⟩
  have h1 : ((E.writers s m (some o) k).all fun p =>
      decide (Leaf.waiting ∉ (s.state p).leaves)) = true :=
    List.all_eq_true.mpr fun q hq' => by simpa using (hq q hq').2
  have h2 : ((E.writers s m (some o) k).any fun p => (s.state p).approx) = false :=
    List.any_eq_false.mpr fun q hq' => by simp [(hq q hq').1]
  simp only [look, reduceCtorEq, and_false, ite_false, hm, h1, h2, ite_true, decide_false] at h
  split at h
  · split at h <;> exact absurd (Fine.val trivial) h
  · split at h
    · exact absurd (Fine.val trivial) h
    · split at h
      · exact absurd (Fine.val trivial) h
      · exact absurd (Fine.val trivial) h
      · rename_i hall found h0 h1'
        cases hf : (E.writers s m (some o) k).flatMap fun p => (s.state p).valuesAt k with
        | nil => exact absurd hf h0
        | cons v vs =>
          cases vs with
          | nil => exact absurd hf (h1' v)
          | cons w vs =>
            refine .conflict ?_ hf
            cases m <;> simp_all

end Engine

/-- **A rule waits for a reason.** If a rule is not settled in a solution, did not
fail and makes only the lookups in `reads`, then one of those has a reason to
wait. Pure operations always answer; a hypothetical query is one of them as long
as its own run settles, which this theorem describes as well. -/
theorem Solution.waits_for {E : Engine} {T : Store} (hT : Solution E T)
    (ho : ∀ f vs, Decided (E.lang.op f vs)) {p : Nat} {rule : Rule}
    (hrule : E.rules[p]? = some rule) (hp : ¬ (T.state p).Settled)
    {reads : Read → Option Nat → Key → Bool}
    (hr : E.outcomeBy ((E.look T).only reads) rule ≠ .error) :
    ∃ m o k, reads m (some o) k = true ∧ E.Waits T m o k := by
  refine Classical.byContradiction fun hno => hp ?_
  have hl : ∀ m o k, Decided ((E.look T).only reads m (some o) k) := by
    intro m o k
    simp only [Look.only]
    split
    · rename_i hm
      exact Classical.byContradiction fun hd => hno ⟨m, o, k, hm, Engine.look_waits hd⟩
    · exact Fine.error
  have hsame : E.outcome T rule = E.outcomeBy ((E.look T).only reads) rule :=
    Engine.outcomeBy_keeps (only_rel (reads := reads) (look := E.look T) (look' := E.look T)
      fun _ _ _ _ => rfl) rule hr
  rcases Engine.outcomeBy_decided hl ho rule with h | ⟨leaves, h, hw⟩
  · exact absurd h hr
  · rw [(hT p).1]
    simp only [Engine.evalRule, hrule, hsame, h]
    refine ⟨rfl, fun hm => hw ?_⟩
    obtain ⟨a, ha, he⟩ := List.mem_filterMap.mp hm
    simp only [id] at he
    exact he ▸ ha

/-- **Without a cycle everything settles.** Give every rule a rank above those of
the rules its lookups may find. If no rule fails, reads `facts` or meets a
conflict, a solution leaves nothing pending. -/
theorem Solution.settles {E : Engine} {T : Store} (hT : Solution E T)
    (ho : ∀ f vs, Decided (E.lang.op f vs)) (reads : Nat → Read → Option Nat → Key → Bool)
    (rank : Nat → Nat)
    (hr : ∀ p rule, E.rules[p]? = some rule →
      E.outcomeBy ((E.look T).only (reads p)) rule ≠ .error)
    (hf : ∀ p o k, reads p .facts o k = false)
    (hc : ∀ p m o k, reads p m (some o) k = true → m = .get ∨ m = .earlier →
      ((E.writers T m (some o) k).flatMap fun q => (T.state q).valuesAt k).length ≤ 1)
    (hrank : ∀ p m o k, reads p m (some o) k = true →
      ∀ q ∈ E.writers T m (some o) k, rank q < rank p) (p : Nat) : (T.state p).Settled := by
  induction h : rank p using Nat.strongRecOn generalizing p with
  | _ n ih =>
    subst h
    cases hrule : E.rules[p]? with
    | none => rw [(hT p).1]; simp [Engine.evalRule, hrule, State.Settled]
    | some rule =>
      refine Classical.byContradiction fun hp => ?_
      obtain ⟨m, o, k, hm, hw⟩ := Solution.waits_for hT ho hrule hp (hr p rule hrule)
      cases hw with
      | facts => simp [hf] at hm
      | rule hq hs => exact hs (ih _ (hrank p m o k hm _ hq) _ rfl)
      | conflict hget hv =>
        have := hc p m o k hm hget
        rw [hv] at this
        simp at this

end YL
