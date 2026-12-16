# Whole-app backup and restore in iCloud Drive

Research checked 2026-12-16.

## Recommendation

**Use iCloud Documents for a predictable jlang folder in Finder.** Enable iCloud Drive on both devices under the same Apple Account. The Mac user opens Finder → iCloud Drive → jlang. Publishing exposes the container’s `Documents` contents to the user and other apps. Keep working files outside that folder. [Apple’s document sample](https://developer.apple.com/documentation/uikit/synchronizing-documents-in-the-icloud-environment) · [Mac user guide](https://support.apple.com/guide/mac-help/store-files-in-icloud-drive-mchle5a61431/mac)

**Ship whole-app recovery first.** A single dated archive should restore the learner’s library, progress, preferences and recorded learning history on a clean installation. Include the journal as JSONL so the same archive supports Mac analysis. Offer continuous telemetry export later only if analysis needs fresher data. Keep multiple generations and an independent copy for long-term recovery. [iCloud Drive syncs changes across devices, and iCloud Backup excludes data already stored in Drive](https://support.apple.com/en-us/108770). [CloudKit](https://developer.apple.com/documentation/cloudkit) stores database records. A CloudKit implementation would still need a file export for Finder.

## Configure the iOS target

The [Xcode project](../../jlang.xcodeproj/project.pbxproj) targets iOS 17, uses automatic signing and a generated plist, and sets build 38 in both configurations. It has no checked-in iCloud entitlements or team assignment. Treat `iCloud.com.jasonashton.jlang` as a proposed container ID. Verify availability on the signing team. Supply the nested dictionary through a source plist merged with generated settings and inspect the built plist and signed entitlements for both configurations. [Xcode plist generation](https://developer.apple.com/documentation/bundleresources/managing-your-app-s-information-property-list)

1. In Signing & Capabilities, add iCloud, enable **iCloud Documents**, and create or select a container. Use the same case-sensitive identifier throughout. With automatic signing, Xcode enables iCloud on the App ID and associates the container. For manual signing, [assign the container to the App ID](https://developer.apple.com/help/account/identifiers/enable-app-capabilities) and [regenerate affected provisioning profiles](https://developer.apple.com/help/account/provisioning-profiles/edit-download-or-delete-profiles).
2. Check the following array entitlements against [Xcode’s configuration guide](https://developer.apple.com/documentation/xcode/configuring-icloud-services) and [Apple’s service values](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.icloud-services). Replace the example ID with the registered one.

| Entitlement | Array contents |
| --- | --- |
| `com.apple.developer.icloud-services` | `CloudDocuments` |
| `com.apple.developer.icloud-container-identifiers` | `iCloud.com.jasonashton.jlang` |
| `com.apple.developer.ubiquity-container-identifiers` | `iCloud.com.jasonashton.jlang` |

3. In the app’s `Info.plist`, add this nested dictionary. **Increase `CFBundleVersion` whenever this metadata changes** and write a real test document before checking Finder visibility. [Apple’s current publishing example](https://developer.apple.com/documentation/uikit/synchronizing-documents-in-the-icloud-environment) uses `ANY`. The [archived plist reference](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/CocoaKeys.html) lists `Any` for unrestricted nesting. Follow the current sample and verify nested folders on device.

```xml
<key>NSUbiquitousContainers</key>
<dict>
    <key>iCloud.com.jasonashton.jlang</key>
    <dict>
        <key>NSUbiquitousContainerIsDocumentScopePublic</key>
        <true/>
        <key>NSUbiquitousContainerName</key>
        <string>jlang</string>
        <key>NSUbiquitousContainerSupportedFolderLevels</key>
        <string>ANY</string>
    </dict>
</dict>
```

## Writing and restoring safely

- **Account and availability.** Check [`ubiquityIdentityToken`](https://developer.apple.com/documentation/foundation/filemanager/ubiquityidentitytoken) and observe `NSUbiquityIdentityDidChange`. Resolve [`FileManager.default.url(forUbiquityContainerIdentifier:)`](https://developer.apple.com/documentation/foundation/filemanager/url%28forubiquitycontaineridentifier%3A%29) off the main thread, then append `Documents`. If either value is nil, retain local data. On account change, discard cached URLs and require confirmation before sending pending files to another account.
- **Writes and offline use.** Stage a complete local copy with a unique name per generation. Coordinate direct file access with [`NSFileCoordinator`](https://developer.apple.com/documentation/foundation/nsfilecoordinator). Keep pending work locally across failures. Show “Uploaded” only when [`ubiquitousItemIsUploadedKey`](https://developer.apple.com/documentation/foundation/urlresourcekey/ubiquitousitemisuploadedkey) confirms it, check [upload errors](https://developer.apple.com/documentation/foundation/urlresourcekey/ubiquitousitemuploadingerrorkey), and retry later. Never wait for upload inside a coordinated read.
- **Restore and conflicts.** Discover snapshots with `NSMetadataQuery`. A listing can arrive before the bytes. Request [download](https://developer.apple.com/documentation/foundation/filemanager/startdownloadingubiquitousitem%28at%3A%29), wait for a readable current copy, then validate the format and contents before replacing local state. If [`NSFileVersion` reports conflicts](https://developer.apple.com/documentation/uikit/synchronizing-documents-in-the-icloud-environment), preserve alternatives for user selection before marking conflicts resolved and removing obsolete versions.

## When the user chooses the folder

For a destination such as an existing iCloud Drive folder, present `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`. The picker also offers local and third-party locations, so label the actual destination. Balance successful security-scoped access with `stopAccessingSecurityScopedResource()`, coordinate reads and writes, and save a bookmark with `.minimalBookmark` for reuse. Resolve it on relaunch and offer the picker again if stale or revoked. This is a useful fallback if the signing team cannot provision a dedicated container. For generic providers report a successful file write only, since the provider may not expose upload confirmation. [Apple’s directory access guide](https://developer.apple.com/documentation/uikit/providing-access-to-directories)

## How this fits jlang

The following is a proposed design for one active iPhone and a Mac that reads the results. It does not merge edits from multiple phones. Treat the two outputs as independent opt-ins. Turning on Mac analysis should never silently upload the library. [Current data inventory](../../README.md) · [Backup and restore definitions](../../GLOSSARY.md)

### 1. Back up and restore the whole app

In **Settings → Backup & Restore**, show the last successful upload, snapshot date, size, and any pending changes. Offer **Back Up Now**, optional automatic backups, **Restore from iCloud Drive** and **Restore from File**. Also offer restore from the empty library on a fresh install. Do not let an empty first launch publish or prune generations before the learner chooses to restore or start fresh.

For the first milestone, prove a round trip through a local file using the same archive format and validation as iCloud. Then add automatic iCloud publication. A restore replaces local state after confirmation. Show the date, books, vocabulary counts, last reading position and review history alongside current counts. Warn about newer local activity. Preserve the current installation if any verification or replacement step fails.

Choose **Back Up Now** plus automatic catch-up after changes, with dated immutable generations. Start with one self-contained archive per generation for simple restore. Measure typical library size first. If books dominate, store immutable book assets once by digest and keep every referenced asset while any retained snapshot needs it. Keep irreplaceable imported EPUBs eligible for [Apple device backup](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup) as well. Show the last verified recoverable generation, missing components, bytes and pending errors.

| Include | Reason |
| --- | --- |
| Catalog, original EPUBs, parsed text and existing covers | Exact sentence positions, content and metadata. Mark an archive missing required assets as incomplete. [Catalog](../../Sources/JlangReader/Library/BookCatalogStore.swift) |
| Word cards, review history, study activity and active study | Preserves vocabulary, FSRS state, encounters, reading pace, goals and streaks. Include explicit absence for stores never created. [Inventory](../../README.md) |
| Allowlisted preferences | Restore useful study and reading settings. Omit API credentials, permission bookmarks and device-specific voice identifiers. [Preference keys](../../App/Design/AppStorageKeys.swift) |
| Learning history | Include committed events as a validated JSONL export after flush. Restore event IDs, ordering, sessions, study days and the collection pause preference. Rebuild local SQLite through a dedicated importer that validates event versions and duplicate IDs. Never replay grades or reading credit from analytics. Keep the hashing key out of readable exports. If secure key recovery is unavailable, mark a new key generation and explain that old and new word hashes cannot be directly compared. Exclude transient export state and rebuildable caches. [SQLite backup API](https://www.sqlite.org/c3ref/backup_finish.html) · [Recorder](../../Sources/JlangReader/Telemetry/LearningRecorder.swift) |

**Settings.** Include appearance, reading mode, typography, highlighting, sort order, review limit, voice preferences and speed. Use an available Apple voice if the selected voice is unavailable. Keep the ElevenLabs API key in Keychain and prompt for setup only if needed. [Reader preferences](../../App/Settings/ReaderPreferences.swift) · [Voice settings and Keychain](../../App/Audio/ElevenLabsAudio.swift)

**Capture.** Serialize a consistent cut of the [library actor](../../Sources/JlangReader/Library/LibraryStore.swift) and recorder. Block new mutations briefly while staging a stable copy, then resume study before compression and network I/O. Per-file atomic saves alone do not create a multi-file transaction. Include a versioned manifest with generation UUID, UTC date, schema versions, relative paths, lengths, hashes, optional components and the telemetry boundary. Validate a staged archive by reopening it. Keep previous verified copies through any failure. [JSON persistence and caches](../../Sources/JlangReader/Persistence/JSONFileStore.swift)

**Restore.** Download a selected generation into isolated staging. Treat Finder-editable contents as untrusted. Bound archive expansion, reject traversal, links and duplicate paths, check hashes and compatible schemas, migrate in staging and open a fresh store there. Verify the current sentence, known counts, study totals and a sample of due cards. Present a preview and require confirmation before replacing existing data. Make a rollback copy and use a recoverable directory swap with a startup recovery marker. Recreate cached stores and the recorder before resuming. Keep cloud publishing off until the restored device is linked. Checksums detect corruption but cannot authenticate a maliciously replaced archive. [Library coordinator](../../Sources/JlangReader/Library/LibraryStore.swift) · [Persistent cache behavior](../../Sources/JlangReader/Persistence/JSONFileStore.swift)

**Independent recovery.** Keep several generations. Copy verified archives to storage outside the synchronized folder on the Mac, ideally with its own backup. Keeping a file downloaded enables offline access but still follows Drive deletions. [Apple archive guidance](https://support.apple.com/en-us/108306) · [Finder behavior](https://support.apple.com/en-gb/guide/mac-help/mchl1a02d711/mac)

### 2. Analyze one backup on the Mac

The proposed layout inside each dated ZIP includes a manifest, library data, preferences and `Telemetry/events.jsonl`. Copy the latest verified archive locally, validate it, then run the existing summary script on the extracted JSONL. Each full backup already contains the earlier history still retained on the phone. Do not concatenate generations. This path requires no separate analytics sync. Keep the archive private because it also contains books and vocabulary.

- **Prove the route today.** Save one existing JSONL export from Settings → Data → Learning data to a private folder in iCloud Drive. On the Mac, select the folder in Finder and choose **Keep Downloaded**. With the repository as the working directory, run `python3 Scripts/summarize_learning.py "/path/to/export.jsonl"`. Dragging the file into Terminal supplies the real path. Confirm the newest session and a few known actions. This works before adding any new capability. Folder visibility does not grant every analysis process permission to read it. Test from the actual Mac account and tool. [Export UI](../../App/Settings/LearningDataView.swift) · [Current script](../../Scripts/summarize_learning.py) · [Apple’s Finder instructions](https://support.apple.com/en-gb/guide/mac-help/mchl1a02d711/mac)
- **What the files can explain.** The journal records where help was used. Word keys and passage revisions are keyed hashes. The analytics file alone cannot tell us whether the learner confused *Martę* with *Marta*. For that analysis add a separately approved local reference on the Mac. Join the matching parsed book by EPUB fingerprint, chapter and half-open sentence range. Include a versioned mapping of revision to location from the phone when needed. Reject mismatches instead of guessing from another edition. A future on-device grammar feature export could avoid sending book text. Keep the hashing key out of the analytics folder. [Event schema](../../Sources/JlangReader/Telemetry/LearningEvent.swift) · [Presentation identity](../../App/App/LearningTelemetry.swift) · [Book fingerprints and position handling](../../Sources/JlangReader/Library/BookCatalogStore.swift)
- **Privacy boundary.** Exports reveal routines and book fingerprints. Word cards can include source sentences. Never share the parent folder as a way of granting access to the telemetry alone. Standard iCloud Drive protection uses Apple-held keys. Advanced Data Protection extends end-to-end encryption to Drive, with some metadata exceptions. Document what leaves the device and use opaque filenames. [Apple data security overview](https://support.apple.com/en-us/102651) · [Word cards](../../Sources/JlangReader/Vocabulary/Vocabulary.swift)

### 3. Optional incremental telemetry export

Keep the writable database local. The journal currently excludes its directory from system backup, exports the whole table in rowid order, and has a text UUID primary key. The recorder resets its sequence on a new process or clear. A timestamp, a study day, a session sequence alone or an implicit SQLite rowid is a poor durable checkpoint. SQLite allows implicit rowids to change. [Journal](../../Sources/JlangReader/Telemetry/LearningJournal.swift) · [Recorder](../../Sources/JlangReader/Telemetry/LearningRecorder.swift) · [SQLite rowid rules](https://sqlite.org/rowidtable.html)

1. Introduce a random stream ID per journal generation and a persistent integer export ordinal assigned transactionally on insertion. Preserve event UUID uniqueness. Migrate prior events in their existing order. Offer existing history versus future activity when enabling. Store the chosen boundary, stream and destination locally. Rotate the stream after clear or replacement-phone restore.
2. At session close, foreground catch-up or **Sync Now**, flush committed events and stage bounded immutable batches locally. Use paths like `Telemetry/v1/<stream>/<first>-<last>-<sha256>.jsonl`. Keep the JSON lines compatible with the manual export. Record the exact pending range and hash before publication. Coordinate the final write, retry the same bytes after interruption and never overwrite a different file at the same identity. Separate local staging, handoff to Drive, confirmed upload where observable, and Mac ingestion. Never promise a midnight delivery. [Apple background execution guidance](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app)
3. On the Mac, extend the script to validate hashes, schema and counts, deduplicate event UUIDs, flag inconsistent duplicates and missing ranges, and process batches in stream order. Preserve a declared predecessor boundary on phone replacement. Recompute affected visits when late chunks arrive. Keep results provisional across gaps. In a local two-visit fixture, reversing input moved the same translation from `translated_first` to `translated_repeat`. The current script orders events within visits but traverses visits in first-seen order. [Summary logic](../../Scripts/summarize_learning.py)
4. Keep manual export working offline. Stop pending exports on pause or account change. Require explicit reconnection before sending historical data to a new account. Distinguish local clear, deleting exported files and retiring historical backups. Prevent a stale pending batch from recreating cleared data. Local deletion cannot retract a Mac copy.

### Release checks

- On a signed physical iPhone, confirm a real session reaches Finder and the actual Mac analysis process can open it after relaunch. Compare event IDs and totals with one manual export taken at the same boundary.
- Exercise no network, full storage, revoked access, account switch, background termination during staging, duplicate delivery, missing files, out-of-order arrival, clock changes and a local clear while upload is pending. The reader must still work.
- Restore onto an empty installation and then a populated one. Test a missing book, truncated file, unsupported schema, interrupted replacement and loss of the newest cloud copy. Prove the previous generation restores without relying on files from the original phone.
