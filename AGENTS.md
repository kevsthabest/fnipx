# Working in this repo

- **SPEC.md is locked.** Implement what it says. If the design is wrong,
  stop and propose an amendment in Handoff.md — never silently diverge.
- **PLAN.md is the work order.** The DOSBox interop audit comes first;
  its verified framing is written back into SPEC.md before the shim is
  built against it.
- **Claim before you touch.** Add a row to the Handoff.md claim log (date,
  seat, step, branch) before starting a step; one branch per task,
  `agent/<role>/<ticket>`.
- **Definition of Done:** the SPEC §6 acceptance evidence (both ends'
  logs, the S6CHECK /M measurement) recorded in Handoff.md.
- **Names:** never the owner's personal name in commits, issues, or PR
  text — write "Decision" or "the owner".
- Comments explain WHY, in plain sentences — never restate the code.
