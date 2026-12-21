# putt-view

Native iOS putting app (Swift, XcodeGen, cloud Mac build). Not The Field scoring repo.

## Putting tracker
Build an offline iPhone trainer for indoor 3–15 ft putts. Goal: independently validated ball and putter measurements, then simulation. Chris owns physical tests; Claude implements and tests. Read docs/PUTTING-STATUS.md first, then only the relevant ticket in docs/Putting-v0.3-Claude.md. Preserve the working Swift counter, native camera and cloud Mac build. Short adjustable stand, roughly 25 inches max; measure coverage, never assume height. No markers or Mevo+ required for basic use. Research mode automatically preserves both objects from 2 s before through 2 s after estimated motion onset, with original timestamps and special attention to ±250 ms. Keep data local and out of Git. Windows is the replay lab. Portable C++ math first; future iOS integration only after parity. Separate estimates from observations and physical validation from synthetic tests. Report checkpoints and update status before handoff.
