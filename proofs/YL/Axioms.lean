import YL

/-! `lake build YL.Axioms` prints what the theorems rest on: only Lean's own axioms. -/

#print axioms YL.Pat.overlaps_iff
#print axioms YL.eval_keeps
#print axioms YL.Engine.evalRule_stable
#print axioms YL.Engine.footprint_covers
#print axioms YL.Engine.footprint_anti
#print axioms YL.Run.later
#print axioms YL.Run.below
#print axioms YL.Run.answer_final
#print axioms YL.Run.agree
#print axioms YL.Solution.found
#print axioms YL.Solution.waits_for
#print axioms YL.Solution.settles
#print axioms YL.Engine.settle_solution
#print axioms YL.Engine.settle_reached
#print axioms YL.Engine.evalRule_unchanged
#print axioms YL.Engine.hypothetical_sound
