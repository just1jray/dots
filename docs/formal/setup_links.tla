---------------------------- MODULE setup_links ----------------------------
(* The part of setup.sh that moves a user's config aside and links the clone's
   copy in its place, across interrupted and repeated runs.
   check_setup_links.py has the same rules. Lines and findings are in
   ../statecharts.md. *)
EXTENDS Naturals, FiniteSets

CONSTANTS
    NTargets,       \* destinations handled per run, in table order
    MaxRuns,        \* how many times setup.sh may be started
    Aliased,        \* targets whose path resolves to the clone's own source
    SameSecond,     \* TRUE if two runs can get the same backup timestamp
    IdleWrites,     \* TRUE if an app may write a config between runs
    RaceWrites,     \* TRUE if an app may write between the mv and the ln
    CopyCanFail     \* TRUE if copying the gitconfig.local template can fail

Targets == 1..NTargets
Ids == {"orig", "new", "src"}
Kinds == {"absent", "file", "dir", "foreign", "stale", "ours", "src", "loop"}

VARIABLES
    pc,         \* idle, check, backup, link, verify, copy, report
    i,          \* target being handled
    force,      \* this run was started with --force
    failed,     \* record_failure was called in this run
    runs, clock,
    dest,       \* what is at each destination: [kind, id]
    backups,    \* set of [t, slot, stamp, id]
    discarded,  \* <<t, id>> the user agreed to lose by passing --force
    created,    \* <<t, id>> of all user data that ever existed
    local,      \* ~/.gitconfig.local exists
    exit        \* result of the last run: none, ok, failed, killed

vars == <<pc, i, force, failed, runs, clock, dest, backups, discarded,
          created, local, exit>>

Obj(k, d) == [kind |-> k, id |-> d]
Absent == Obj("absent", "none")
UserKinds == {"file", "dir", "foreign"}

\* An aliased source exists only while it still sits at the destination.
SourceExists(t) == t \notin Aliased \/ dest[t].kind = "src"

InitialAt(t) ==
    IF t \in Aliased
    THEN {Obj("src", "src")}
    ELSE {Absent, Obj("stale", "none")} \cup {Obj(k, "orig") : k \in UserKinds}

Init ==
    /\ pc = "idle" /\ i = 1 /\ force = FALSE /\ failed = FALSE
    /\ runs = 0 /\ clock = 0
    /\ dest \in {d \in [Targets -> UNION {InitialAt(t) : t \in Targets}] :
                    \A t \in Targets : d[t] \in InitialAt(t)}
    /\ backups = {} /\ discarded = {}
    /\ created = {<<t, "orig">> : t \in {u \in Targets : dest[u].id = "orig"}}
    /\ local \in BOOLEAN
    /\ exit = "none"

Start ==
    /\ pc = "idle" /\ runs < MaxRuns
    /\ runs' = runs + 1
    /\ clock' \in (IF SameSecond THEN {clock, clock + 1} ELSE {clock + 1})
    /\ force' \in BOOLEAN
    /\ pc' = "check" /\ i' = 1 /\ failed' = FALSE /\ exit' = "none"
    /\ UNCHANGED <<dest, backups, discarded, created, local>>

\* Leave the current target. bad says whether it counts as a failure.
Next1(bad) ==
    /\ failed' = (failed \/ bad)
    /\ IF i < NTargets
       THEN i' = i + 1 /\ pc' = "check"
       ELSE i' = 1 /\ pc' = "copy"

RunConst == UNCHANGED <<force, runs, clock, created, local, exit>>

Check ==
    /\ pc = "check"
    /\ IF ~SourceExists(i) THEN Next1(TRUE)
       ELSE IF dest[i].kind = "ours" THEN Next1(FALSE)
       ELSE pc' = "backup" /\ UNCHANGED <<i, failed>>
    /\ UNCHANGED <<dest, backups, discarded>> /\ RunConst

\* Nothing there, or a link into a dots checkout, which is just removed.
BackupNotNeeded ==
    /\ pc = "backup" /\ dest[i].kind \in {"absent", "stale"}
    /\ dest' = [dest EXCEPT ![i] = Absent]
    /\ pc' = "link"
    /\ UNCHANGED <<i, failed, backups, discarded>> /\ RunConst

BackupForce ==
    /\ pc = "backup" /\ dest[i].kind \in UserKinds \cup {"src"} /\ force
    /\ discarded' = discarded \cup {<<i, dest[i].id>>}
    /\ dest' = [dest EXCEPT ![i] = Absent]
    /\ pc' = "link"
    /\ UNCHANGED <<i, failed, backups>> /\ RunConst

Slot(k) == IF k \in {"dir", "src"} THEN "backup" ELSE "old"

\* mv replaces an existing file of the same name. A directory moved onto an
\* existing directory goes inside it, so nothing is replaced.
BackupMove ==
    /\ pc = "backup" /\ dest[i].kind \in UserKinds \cup {"src"} /\ ~force
    /\ LET s == Slot(dest[i].kind)
           kept == IF s = "backup" THEN backups
                   ELSE {b \in backups :
                           ~(b.t = i /\ b.slot = s /\ b.stamp = clock)}
       IN backups' = kept \cup
              {[t |-> i, slot |-> s, stamp |-> clock, id |-> dest[i].id]}
    /\ dest' = [dest EXCEPT ![i] = Absent]
    /\ pc' = "link"
    /\ UNCHANGED <<i, failed, discarded>> /\ RunConst

BackupFails ==
    /\ pc = "backup" /\ dest[i].kind \in UserKinds \cup {"src"}
    /\ Next1(TRUE)
    /\ UNCHANGED <<dest, backups, discarded>> /\ RunConst

\* ln -sfn replaces whatever file is at the destination by now.
LinkOk ==
    /\ pc = "link"
    /\ dest' = [dest EXCEPT ![i] =
                  Obj(IF i \in Aliased THEN "loop" ELSE "ours", "none")]
    /\ pc' = "verify"
    /\ UNCHANGED <<i, failed, backups, discarded>> /\ RunConst

LinkFails ==
    /\ pc = "link"
    /\ Next1(TRUE)
    /\ UNCHANGED <<dest, backups, discarded>> /\ RunConst

Verify ==
    /\ pc = "verify"
    /\ IF dest[i].kind = "ours"
       THEN Next1(FALSE) /\ UNCHANGED dest
       ELSE Next1(TRUE) /\ dest' = [dest EXCEPT ![i] = Absent]
    /\ UNCHANGED <<backups, discarded>> /\ RunConst

CopyOk ==
    /\ pc = "copy" /\ pc' = "report" /\ local' = TRUE
    /\ UNCHANGED <<i, force, failed, runs, clock, dest, backups, discarded,
                   created, exit>>

\* The script logs an error here but does not call record_failure.
CopyFails ==
    /\ pc = "copy" /\ CopyCanFail /\ ~local /\ pc' = "report"
    /\ UNCHANGED <<i, force, failed, runs, clock, dest, backups, discarded,
                   created, local, exit>>

Report ==
    /\ pc = "report" /\ pc' = "idle"
    /\ exit' = IF failed THEN "failed" ELSE "ok"
    /\ force' = FALSE /\ failed' = FALSE
    /\ UNCHANGED <<i, runs, clock, dest, backups, discarded, created, local>>

\* Ctrl-C, a crash or a power cut at any step.
Kill ==
    /\ pc # "idle" /\ pc' = "idle" /\ exit' = "killed"
    /\ i' = 1 /\ force' = FALSE /\ failed' = FALSE
    /\ UNCHANGED <<runs, clock, dest, backups, discarded, created, local>>

\* An app saves its config once per target: to an empty path, or by replacing
\* the link with a regular file.
AppWrite(t) ==
    /\ t \notin Aliased /\ <<t, "new">> \notin created
    /\ \/ IdleWrites /\ pc = "idle" /\ dest[t].kind \in {"absent", "ours"}
       \/ RaceWrites /\ pc = "link" /\ t = i /\ dest[t].kind = "absent"
    /\ dest' = [dest EXCEPT ![t] = Obj("file", "new")]
    /\ created' = created \cup {<<t, "new">>}
    /\ exit' = "none"
    /\ UNCHANGED <<pc, i, force, failed, runs, clock, backups, discarded, local>>

Next ==
    \/ Start \/ Check
    \/ BackupNotNeeded \/ BackupForce \/ BackupMove \/ BackupFails
    \/ LinkOk \/ LinkFails \/ Verify
    \/ CopyOk \/ CopyFails \/ Report \/ Kill
    \/ \E t \in Targets : AppWrite(t)

Spec == Init /\ [][Next]_vars

----------------------------------------------------------------------------
TypeOK ==
    /\ pc \in {"idle", "check", "backup", "link", "verify", "copy", "report"}
    /\ i \in Targets /\ force \in BOOLEAN /\ failed \in BOOLEAN
    /\ runs \in 0..MaxRuns /\ clock \in 0..MaxRuns
    /\ dest \in [Targets -> [kind : Kinds, id : Ids \cup {"none"}]]
    /\ backups \subseteq [t : Targets, slot : {"old", "backup"},
                          stamp : 0..MaxRuns, id : Ids]
    /\ discarded \subseteq Targets \X Ids
    /\ created \subseteq Targets \X Ids
    /\ local \in BOOLEAN
    /\ exit \in {"none", "ok", "failed", "killed"}

\* User data is at its path, in a backup, or was given up with --force.
NoUserDataLost ==
    \A c \in created :
        \/ dest[c[1]].id = c[2]
        \/ \E b \in backups : b.t = c[1] /\ b.id = c[2]
        \/ c \in discarded

\* Setup never removes a file from the clone it runs from.
CloneIntact == \A t \in Targets : SourceExists(t)

\* Exit 0 means every link is in place and gitconfig.local exists.
SuccessIsComplete ==
    exit = "ok" => local /\ \A t \in Targets : dest[t].kind = "ours"
============================================================================
