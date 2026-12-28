# UNISA curriculum collection and import procedure

## 1. Establish the source record

For each active qualification, capture its exact database identity:

- qualification code
- exact qualification name
- college
- stream (blank only when the qualification has no stream)

Find the official UNISA qualification curriculum page or official curriculum PDF. Admission requirements pages are not sufficient evidence of module membership. Record the source URL and the curriculum year/intake where shown.

## 2. Capture one row per module relationship

Use the CSV template. A module shared by five qualifications appears once in the module catalogue but has five qualification-module rows.

Required relationship fields:

- module code and official module name
- academic year and study level (use the official structure; leave blank only if UNISA does not specify)
- selection type: `compulsory` or `elective`
- selection group and group choose-count for grouped electives
- source URL, source-checked flag and verification status

For grouped electives, give every option the same `selection_group` and `group_select_count`. Example: a group of three where students choose one has choose-count `1` on all three rows.

## 3. Verify before marking verified

A reviewer must confirm that the cited official UNISA source supports:

1. the qualification identity and stream;
2. every module code and name;
3. compulsory/elective status;
4. year/level placement;
5. elective group rules and choose-count;
6. applicable transitional or replacement arrangements.

Set `source_checked=yes` and `verification_status=verified` only after all six checks that apply are complete. Otherwise use `pending_review`. Do not infer curricula from similar qualifications or from the mere presence of a module in the catalogue.

## 4. Pilot before scaling

Pilot five qualifications across different colleges, including at least one qualification with a stream and one with elective groups. Compare every row with the official source, run the validator, inspect generated SQL, and verify imported counts in Supabase. Fix the workflow before processing the remaining qualifications.

## 5. Import in two stages

The generated SQL first inserts missing module catalogue records, then inserts or updates qualification-module relationships. It resolves qualifications by code + exact name + college + stream and deliberately skips unresolved or ambiguous matches.

Before executing a batch:
- review the JSON report;
- review the SQL;
- confirm there are no blocking errors;
- confirm the expected qualification IDs and row counts;
- run a small batch first.

After executing, query back the qualification-module rows and compare codes, counts, statuses and elective groups with the source.

## 6. Audit progress

Track these measures separately:

- active qualifications;
- qualifications with no mappings;
- qualifications with any mappings;
- qualifications with verified mappings;
- total unique module codes;
- verified and pending relationship rows;
- unresolved/ambiguous qualification identities;
- source URLs and curriculum year coverage.

A qualification is not complete merely because it has one or more mappings. Mark it curriculum-complete only after its full official curriculum and selection rules have been reconciled.
