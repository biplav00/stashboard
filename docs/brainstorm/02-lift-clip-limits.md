# Lift the image, video and file limits

**Moment:** you copied a huge screenshot or a video, and later it is not in the list, or it says "File not found" because the original was moved or deleted.
**Goal:** if it was copied, it can be pasted again.

## Fixes (no decision needed)

- **Images over 20 MB** are skipped without a word. Remove the cap.
- **Formatting over 5 MB** is dropped without a word. Remove the cap.
- **Raw video data** (an app that copies a movie itself, not a file) is ignored. Save it like an image.
- **Several files** can't be ⌥-dragged out together. Needs an AppKit drag session.

The limits that stay are the ones you choose: number of items, and age (below).

## Copied files and videos

| Approach | Good | Bad |
|---|---|---|
| **A. Keep an APFS clone when possible** | Instant, no extra space while the original exists, any size; still pastes after the original is gone | Deleting the original doesn't free its space, or remove its contents from this Mac, until the clip goes. macOS may ask for access to folders such as Downloads |
| B. Full copies up to a size limit | Works from external disks too | Slow, doubles disk use, brings a limit back |
| C. Remember the location only (today) | No space, nothing kept behind your back | Moved or deleted files are lost |

**Recommend A.** Paste the original while it exists, the clone when it doesn't. Files on another disk can't be cloned; see the next section.

## Store everything, and delete it by age (asked for 2026-12-28)

- Everything copied is saved in Stashboard's data folder, including files and videos. A file on another disk gets a real copy, which takes time and space.
- **Location:** stay in `~/Library/Application Support/Stashboard/`. Not inside `Stashboard.app`: installing an update replaces the app and would delete the history, and changing its contents breaks its signature.
- **Keep items for:** 1, 2, 7 or 30 days, or Forever (default, so an update deletes nothing). Pinned items are always kept. Works alongside the item count.
- Age counts from the last copy or paste, the same date that orders the list. Checked at launch and while running.
- Choosing a shorter time asks first if it would delete something.

## Impact

- **Saved data:** clones go in `blobs/` and are deleted with their item. Existing history loads unchanged.
- **Privacy:** the readme says files are not copied. It must change with A.
- **Dependencies:** none.

## Decisions (2026-12-28)

1. Keep copies of files, in the current data folder.
2. Previews as in the mock.
3. Keep items for: Forever by default.

## Built differently from the plan

- Whole disks, folders that contain the data folder, and files from other disks that would leave under 5 GB free are remembered by location only.
- Settings has an Open Data Folder button.

## Facts

- Cloning a 500 MB file took 0.15 ms and used no measurable space; the clone survived deleting the original; folders clone too: tested 2026-12-28.
- An app that copies only JPEG or GIF data already works, because macOS offers a TIFF version: tested 2026-12-28. A GIF loses its animation.
- Guess: macOS asks once per protected folder (Desktop, Documents, Downloads), and again after an update because releases are ad-hoc signed.
