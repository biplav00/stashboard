# Remove entries whose data is gone

**Moment:** some rows in the popup say "File not found" and can't be pasted.
**Goal:** everything in the list can be pasted.

## Proposal

- Checked where files are checked today, when the popup opens, off the main thread. Images get checked too.
- An entry goes when neither the original nor our copy exists. If only some of several files are gone, it stays and pastes the rest.
- An original moved or deleted while our copy exists changes nothing: it still pastes.
- **Unplugged disks:** some files are remembered by location only (see 02). If the disk isn't connected, the entry stays, shown as "File not found".
- **Pinned entries** go too when nothing is left to paste.

## Decisions (2026-12-29)

- "Keep in history" and "Keep items for" stay as two settings. Merging them was considered and dropped: the count stops endless growth, the age clears old copies.
- Proposal approved, pinned entries included.
- Added while building: a folder macOS won't let us look into doesn't count as gone, so its entries stay.
