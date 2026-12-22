# squirrel-mode

A cross-platform AI coding-assistant extension that reshapes how the assistant communicates, so that people with ADHD can process the output. It changes response *shape*, never response *content*.

## Language

### The product

**squirrel-mode**:
The project and its brand. The repository name.
_Avoid_: squirrel mode (two words), Squirrel Mode

**squirrel**:
The installed plugin's identifier, and therefore the command namespace (`/squirrel:init`). Distinct from the project name on purpose: the namespace is typed dozens of times a day, the brand is read once.
_Avoid_: plugin name, package name

**Target**:
One of the four assistants squirrel-mode installs into: Claude Code, Codex, Cursor, Antigravity CLI. Each target supports a different subset of the feature set.
_Avoid_: platform, host, client, IDE

### What shapes the output

**Base rules**:
The formatting constraints that apply to every response — answer first, numbered steps, no preamble, no tangents. Most trace to a specific research finding; the rest are declared design decisions instead — see [RESEARCH.md](./docs/RESEARCH.md) for which is which. They are the product; everything else exists to deliver or adapt them.
_Avoid_: formatting rules, style rules, the skill, instructions

**Profile**:
A user's personal calibration of the base rules — their language, tolerance for list length, how much explanation they want per code block. One profile per person, shared across all their projects. Its existence is what separates squirrel-mode from a fixed rule list.
_Avoid_: config, settings, preferences, user config

**Calibration**:
The guided interview that produces a profile: one multiple-choice question per message, always exactly seven of them — a fixed count, not a maximum. `/squirrel:init` numbers each one in the literal form `Question N of 7` and assembles all 11 profile fields at the end, unconditionally. The interview's shape obeys the base rules it is configuring.
_Avoid_: onboarding, setup, wizard, init

**Global behavior rule**:
A permanent instruction about how the assistant works in every project, approved by the user and kept in `~/.squirrel/global-rules.md`. It loads at session start. A Profile calibrates response shape and a Memory is recalled only on request; a global behavior rule is neither.
_Avoid_: global memory, global prompt, custom instruction

### What survives interruption

**Checkpoint**:
A per-project record of the current mental model: what is being worked on, the single next step, and unresolved decisions. Exists so that returning after an interruption costs seconds instead of the usual recovery tax. Its `_Avoid_` list reserves "memory" against a live term, not a hypothetical one: a **Memory** is a different thing with its own entry below, and calling a checkpoint one collapses the distinction the hoard exists to draw.
_Avoid_: state file, session file, memory, context file

**Done log**:
The accumulated list of completed work inside a checkpoint. Its purpose is emotional, not operational: it exists to be read back to the user before anything else. See [RESEARCH.md](./docs/RESEARCH.md) for what the evidence does and does not support here — the stronger framing this project started with turned out to be unsourced.
_Avoid_: history, changelog, completed tasks

**Parking lot**:
Tangent ideas captured explicitly and excluded from the plan in the same gesture. Capturing them is what makes narrowing the plan feel like a decision rather than a loss.
_Avoid_: backlog, icebox, TODO, notes

**Scope guard**:
The single-line flag raised when the conversation drifts from the declared task. It offers to park the tangent and never argues.
_Avoid_: drift detection, focus check, nag

### What outlives the project

**hoard**:
squirrel-mode's durable cross-project memory, machine-wide and personal, at `~/.squirrel/hoard/`. Named for scatter-hoarding: squirrels bury nuts across a territory and recover them from memory. Distinct from the checkpoint in what it holds — the checkpoint carries this session's working state, the hoard carries what was learned. Lowercase, like `squirrel`, because it is typed as part of a path far more often than it is read as a name.
_Avoid_: memory bank, knowledge base

**Memory**:
One atomic unit in the hoard: a title, a short body, and its frontmatter. Small enough that a memory needing three paragraphs is two memories. The word is reserved for this and never for a checkpoint — see the Checkpoint entry above, whose `_Avoid_` list is the other half of the same rule.
_Avoid_: note, entry, fact, record

**Layer**:
Of the hoard: `global` (about the user) or `project` (about one repository). Every memory is in exactly one. `global` is the name `scripts/hoard-search.sh` and the directory on disk both use; "shared" is not a second name for it. Unrelated to the always-on rules each target installs, which this document does not call a layer.
_Avoid_: namespace

### What restructures input

**Digest**:
The act of taking messy inbound content — a rambling ticket, a wall-of-text email, unstructured notes — and reshaping it into an actionable brief. Applies the base rules to content the user received rather than to the assistant's own output.
_Avoid_: summary, TL;DR, brief, parse
