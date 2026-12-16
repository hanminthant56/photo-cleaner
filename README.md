# Photo Cleaner

Native SwiftUI photo and video sorting for iPhone. Requires iOS 17+ and Xcode 15+. Build with Xcode 26+ for native Liquid Glass on iOS 26+; older versions use a material fallback.

## Run on your Mac

Open `PhotoCleaner.xcodeproj`, select your signing team for a physical iPhone, select the device or simulator, and press Command-R. No third-party dependencies are needed. Add photos/videos to a simulator before testing (drag media onto the simulator).

## Workflow

- Tap Choose Photo Access. Choose full access for the whole library, or selected access for a subset. Denied/restricted access shows a Settings button; limited access is indicated in the app.
- The queue contains accessible, undecided photos and videos, newest first. Cards use an approximately 5:7 portrait frame, adapting to the screen. Media fits inside the frame without cropping.
- Swipe left to stage an item in **Recently Removed**. Swipe right to add it to **Kept**. Both remove the item from the queue. A red trash badge / green heart badge follows the drag, with a light haptic on commit.
- Short drags snap back. Downward swipes open Add to Album. Upward swipes reuse the last successfully used album, or open the picker if no writable previous album exists. Double-taps toggle Favorites in Apple Photos without sorting the item. A spring heart/sparkle animation confirms adding a favorite, and a mint outlined heart gently shrinks and fades to confirm removal. A bottom-right heart badge marks existing favorites. The animation appears only after the Photos update succeeds.
- Tap the play button once to open and play a video, including iCloud media when available. Dismissing playback pauses it.
- The title's three-dot menu selects **All Photos** (the remaining queue), **Kept**, or **Recently Removed**. Collections use a grid; tap an item to inspect/play it or return it to the queue.
- Decisions are stored locally on this installation using Photos asset identifiers and survive relaunches. These collections are app-only, not albums created in Apple Photos. Swiping does not delete or modify originals. Double-tapping changes their Apple Photos favorite flag. Recently Removed offers explicit, confirmed deletion through Apple Photos. Uninstalling the app resets its decisions.
- Returning to the app refreshes library access and media. Unavailable iCloud items display an error rather than blocking the deck.

## Device validation checklist

1. Grant full access on a populated library and confirm photos and videos appear. Also test selected-only, denied, empty-library, and permission changes in Settings.
2. Swipe a photo left and another right. Check the direction badges, next-card handoff, collection contents, and that originals remain in Apple Photos.
3. Relaunch: decided items must remain out of the queue. Restore one through its collection and verify it returns.
4. Play a local video and an iCloud video; dismiss playback and verify audio stops.
5. Try short drags, vertical drags, rapid swipes, and VoiceOver's named Keep/Move to Recently Removed actions. Check Reduce Motion and large text on a smaller device.
6. Finish the queue, add a photo to Apple Photos, and return to the app; the new item should appear.

This Linux cloud workspace has no Xcode/iOS SDK. Source/configuration checks are performed here; iOS compilation, permissions, playback, and simulator/device behavior require validation on your Mac.

## Select and bulk actions

In Kept or Recently Removed, tap **Select**. Tap thumbnails or start a sideways drag across a row, then continue through the grid to select a range. Starting on a selected item deselects the range. Dragging back toward the starting item contracts the range. Ordinary vertical drags scroll between selection gestures. During an active range selection, hold near the top or bottom edge to scroll automatically; the speed increases toward the edge and selection continues through new rows. Select All, Deselect All, and Done are also available.

An action tray slides up for one or more selected items. **Return to Swipe Queue** restores all selected items in one operation. Recently Removed additionally offers **Delete**. With no selection, **Delete All** targets only the current Recently Removed collection, never the Kept collection or the remaining queue.

Deletion first shows an app confirmation with the item count, then uses the Photos system deletion request. If iOS denies the request or the user cancels it, decisions and collection records remain intact and an error is shown. Only a successful request clears the deleted IDs and refreshes the library. Apple Photos normally retains deleted items in its own Recently Deleted album for 30 days; this app does not bypass that recovery period. With limited access, bulk actions include only accessible items.

Test on a disposable set of media on a simulator/device:

- Select/deselect individual photos and videos, paint ranges in either direction, reverse a drag, scroll and continue selecting, and test Select All/Done.
- In Kept, select multiple items and return them to the queue; confirm they leave Kept and stay in Apple Photos.
- In Recently Removed, cancel Delete and Delete All at the app confirmation, and cancel/deny at the iOS prompt. All app records should remain.
- Confirm a selected deletion removes only the selected staged originals. Confirm Delete All with no selection removes only the staged collection. Verify Kept and undecided items remain in Apple Photos.
- Check deleted items in Apple Photos’ Recently Deleted album, relaunch the app, and verify no deleted items reappear in the queue.
- Test failed deletion (for example a system-restricted asset), empty collections, limited access, VoiceOver selection, large text, and Reduce Motion.

## Single-item deletion and Favorites validation

- Open an item in Recently Removed. Verify both Return to Swipe Queue and Delete appear. Cancel Delete and confirm the item remains. Confirm it and the iOS prompt; the detail view should close and the item should leave both the collection and the Apple Photos library. Kept item details must not offer Delete.
- Double-tap a non-favorite card. Verify the pink heart animation and favorite badge, then check the same item in Apple Photos Favorites. Double-tap again and confirm the mint outlined heart, removed badge, and removal from Apple Photos Favorites.
- Relaunch or change favorites in Apple Photos and return: badges should reflect the refreshed library. Favoriting must not add an item to Kept or remove it from the queue.
- Deny/cancel a favorite update if the system prompts: an error should appear without a success animation or a changed badge. Test repeated double-taps, swiping after a favorite update, Reduce Motion, and VoiceOver’s named favorite action.

## Favorite protection

Left-swiping a favorite returns the card to place and asks you to remove its favorite status first (double-tap the card). Single-item Delete, selected Delete, and Delete All also re-fetch the current Photos assets and reject the entire request if any target is a favorite. No non-favorite items in a mixed request are deleted. Remove the favorite heart in Apple Photos, or restore the item to the swipe queue and double-tap it, then retry.

Test a favorite left swipe, single-item deletion of an already-staged favorite, and a mixed favorite/non-favorite Delete All. Verify an error appears, no items move/delete, and selection remains. Remove the favorite flag and confirm the same operation succeeds.

## Paging and albums

Open a Kept or Recently Removed item and swipe horizontally to page through that collection. A position counter tracks the visible item; Return to Swipe Queue and Delete apply to the currently displayed item. Videos retain an explicit play button. Delete confirmation captures that item and favorites remain protected.

Swipe a queue card down to open a minimal Add to Album sheet, tap its bottom-left album button, or use its VoiceOver Add to album action. Tap an editable album to add the photo/video in Apple Photos. Smart/system/read-only albums are not listed as writable destinations. New Album asks for a nonempty name and creates the album and adds the item in one Photos transaction. A saved checkmark appears only on success. Cancel and errors leave the card in the queue; a successful album save moves the item to Kept and removes it from the queue.

Validate on your Mac/device:

- Open a middle item in each collection; swipe both ways and verify the counter, photos, video play buttons, and current-item restore/delete behavior. Check both ends of the collection.
- Swipe a photo and video down. Add each to an existing album and verify it in Apple Photos. Repeat adding to the same album; there should be no duplicated asset.
- Create an album, verify both its name and contents in Apple Photos, and confirm the item moves to Kept and disappears from the queue, including after relaunch.
- Test Cancel, an empty/whitespace name, limited photo access, no writable albums, system write denial, and VoiceOver Add to album.

After an existing-album or new-album save succeeds, the confirmation reads “Added to [album name] · Kept” and the next pending card becomes available. Kept is an app collection; no extra Apple Photos album named Kept is created. Test both album-save paths, cancel/error paths, and persistence after relaunch.

## Edge-selection and downward-swipe regression checks

With several screenfuls of Kept/Recently Removed media, enter Select, start a sideways range drag, and hold near the bottom edge without lifting. Confirm new rows scroll into view and become selected. Move toward the center to stop scrolling, then the top edge to reverse. Lift, cancel, leave the collection, or tap Done: scrolling must stop. Verify range deselection and reversing toward the anchor preserve pre-existing selections. Test both the first/last rows, large text, the action tray appearing, and Reduce Motion.

On the queue, test slow downward drags past 64 points and quick downward flicks, including slightly diagonal movements. The album picker should open. Short drags must snap back; left/right sorting and video play taps must still work. Verify the new album button opens the same picker and successful saves still move the item to Kept.

## Fixed gesture viewports

Main-card drags now measure translation in the fixed `swipeDeck` space, rather than the moving card. A downward drag shows a top-centered Album badge; horizontal drags show only Keep/Remove. Verify downward drags and flicks actually open the album picker, including drags starting over the image and its empty letterbox region.

The collection detail viewer uses a fixed-size, explicit three-item paging viewport instead of SwiftUI’s page-style TabView. Swipe left for the next item, right for the previous, or use the small chevron controls. At either end the image springs back. The counter and actions must track the visible item, including videos. Use Done to close; sheet swipe-to-dismiss is disabled to avoid competing gestures. Test repeated forward/backward swipes, short drags, boundary bounce, video playback, current-item restore/delete, and favorite protection.

## Swipe up: repeat last album

The app remembers the identifier of the last album successfully used, including newly created albums. Swipe up to add the current photo/video there and move it to Kept after Photos confirms success. A compact “Add to [name]” badge truncates long names in the middle; the success notice reads “Added to [name] · Kept.” Swipe down always opens the picker to choose a different album.

With no prior successful choice, or when that album is unavailable/read-only, swipe up opens the picker. Cancelled and failed saves never mark an item Kept or change the remembered album. Verify both existing/new-album paths, relaunch persistence, an album renamed/deleted in Photos, long names, limited access, failed writes, and rapid repeat swipes. Confirm original favorite and delete protection still apply.

## Kept collection actions

Kept now offers **Return All to Swipe Queue** when no items are selected, with a confirmation and item count. This resets only the app review decisions; existing Apple Photos albums and favorite flags remain unchanged.

Selected items in Kept offer both **Return to Swipe Queue** and **Delete**. Opening an individual Kept item also offers Delete. Both use the same Apple Photos confirmation, fresh favorite check, and success-only cleanup as Recently Removed. Delete All remains exclusive to Recently Removed. Favorite-containing deletion requests are blocked in full.

Verify Return All cancel/confirm, that only Kept decisions reset, persistence after relaunch, selected and single-item Kept deletion cancel/success, and favorite protection for both. On single-item deletion, verify the visible item is the one targeted after paging. iOS compilation and Photos behavior still require Xcode/device testing.

## Collection order

Kept and Recently Removed show the most recently reviewed items first, using locally persisted decision timestamps. This includes album saves that move items to Kept. Opening either collection starts with these newest items, and its detail viewer uses the same order. Restoring an item clears its review timestamp; sorting it again assigns a new timestamp. Existing decisions from older versions have no recorded review time, so they retain newest-photo-first ordering below newly reviewed items.

Check with an old photo: keep it and confirm it appears first even above newer photos. Do the same for Recently Removed. Relaunch and verify the order persists; restore and re-review an item, and verify it moves to the front again.

## Drag-selection performance

Collection items and their index lookup are cached until library/review data changes. Hit-testing examines laid-out cells, selection updates only when the endpoint changes, and only the changed range is applied. Entering Select reserves tray space to avoid moving the grid under the finger. Auto-scroll ramps speed using display-frame elapsed time and stops when the gesture ends.

On a physical phone with a large collection, test slow/fast range drags, reversing across the anchor, selecting/deselecting preselected items, and scrolling at both edges. Confirm the first selection does not shift the grid and lifting stops scrolling. Portable range-invariant checks run in the cloud; actual touch smoothness and iOS compilation require Mac/device validation.

## Faster photo viewing and swipe-down return

Grid, card, and viewer images share a bounded in-memory preview cache keyed by Photos identifier and modification time. The detail viewer can immediately display the loaded grid preview, accepts opportunistic low-resolution PhotoKit callbacks, and upgrades it while the larger image loads. Neighboring pages are loaded ahead, completed target-size requests are cached, and obsolete requests are cancelled with generation checks to prevent stale callbacks from changing reused views. iCloud-only images can still need a network download; immediate full-resolution display is not guaranteed.

In a Kept/Recently Removed item viewer, drag down past 72 points or flick down to close and return to that collection grid. Short drags spring back, horizontal drags still page, and closing does not restore or change the item’s review decision. Video playback remains a separate player sheet.

Test opening a visible thumbnail, paging forward/back, returning to a previously seen item, an edited photo, rapid open/close, iCloud-only media, and low-memory cache eviction. Verify downward close and horizontal navigation independently, plus short drags, Reduce Motion, and deletion confirmation/busy-state protection. Device timing still needs physical-phone validation.

## Pinch zoom and smooth viewer dismissal

Pinch queue cards and collection-viewer photos/posters to zoom from 1× to 5×. While zoomed, one-finger drags pan within bounds instead of sorting, album shortcuts, paging, or dismissal. Pinch back to 1× to resume those gestures; VoiceOver also offers Reset zoom. Double-tap still toggles Favorites on queue cards. Zoom resets on a new card/page, and viewer zoom does not alter the asset.

At 1× in the collection viewer, downward dragging follows your finger and scales the photo gently. A committed downward swipe continues out and fades the viewer before returning to the same grid; short drags spring back. Reduce Motion skips the movement. Deletion/confirmation and page-transition locks remain in effect.

Physical-device checks: pinch in/out repeatedly, pan to each edge at several zoom levels, zoom out while panned, verify no sort/album actions while pinching/panning, and verify Favorites double-tap remains. Swipe down slowly/quickly, cancel a short drag, page horizontally afterward, play a video, and test Reduce Motion. iOS compilation and gesture feel remain device validation steps.

## Temporary pinch zoom

Pinch-in/out changes magnification while touching the image. Releasing either card/viewer pinch returns scale and pan to the original 1× position with a gentle spring. Gesture-state cleanup also resets zoom when a pinch is interrupted. Reduce Motion restores without the spring. Zoom is no longer retained after release; double-tap Favorites and swipe actions remain unchanged.

On device, release at several magnifications and interrupt a pinch; check both surfaces settle smoothly, return to the original framing, and do not trigger sorting, paging, album actions, or dismissal during release.

## Pinch focal point and shrinking

Pinching now ranges from 0.5× to 5× while held. Both the main card and the collection viewer use the gesture’s initial pinch midpoint as their focal point, rather than always zooming into the center. Scaling uses fixed image viewports, with a compensating translation that keeps the touched image location stationary. Release still springs scale and position back to the original framing.

Test pinches at each corner, edges, and center; check both shrinking and enlarging, reversing within the same pinch, portrait/landscape photos, and rapid pinch release. Verify the chosen focal point stays under the fingers and release does not trigger a swipe action. Actual iOS gesture testing remains required.

## Moving while pinching

Cards and collection photos now use simultaneous native pinch and two-finger pan recognition. The image follows the moving finger midpoint while scale changes (including below 1×), instead of holding the initial midpoint in place. Lifting/cancelling ends the session and restores the original framing with the existing spring. The transparent gesture marker does not replace tap targets; native recognizers are removed when their view leaves the hierarchy.

Physical-device checks: keep two fingers touching and translate at constant spacing, translate while enlarging, translate while shrinking, change direction, and lift one/both fingers. Confirm no sudden jump, sorting, album action, or paging occurs during the two-finger interaction. Test several rapid sessions, video play taps afterward, double-tap Favorites, sheet opening/closing, and Reduce Motion. Cloud checks cover transform math and source wiring; native gesture behavior needs iPhone testing.

## Native viewer dismissal (replaces custom fade)

Collection viewers now use the native iOS sheet’s interactive downward dismissal. The custom photo drop, scale, fade-out, and unanimated second dismissal have been removed. Horizontal paging observes gestures simultaneously so it does not take priority over the sheet’s downward pan. Native dismissal is disabled during pinching, horizontal paging, and delete confirmation/requests. Done remains available.

On device, drag down slowly and reverse before release to verify the system cancels smoothly; complete a downward flick to return to the same collection without a fade. Also verify horizontal/diagonal paging, pinch release, video playback dismissal, and delete confirmation locks. This is native sheet behavior, not a custom reproduction of Apple Photos’ thumbnail-zoom transition.

## Return photos to their grid slots

The collection viewer is now an in-place overlay in the same SwiftUI hierarchy as the grid, replacing sheet-based viewing. Shared photo IDs and a matched-geometry namespace connect each grid thumbnail to its enlarged image. A downward drag reveals the grid behind the photo; commit returns the photo to its thumbnail slot with a spring. A short drag restores the viewer. Paging updates the source slot, and the underlying grid brings offscreen destinations into view without an extra scrolling animation. The photo itself has no fade transition.

Validate on iPhone: open a thumbnail and close by downward swipe/Done; cancel midway; navigate several items (including offscreen items) and close; verify the currently displayed photo lands in its own slot. Check cached previews, pinch-release, video presentation, selection mode, Reduce Motion, and single-item restore/delete. Matched-geometry behavior and device gesture feel remain unverified in this Linux workspace.

## Browsing/return transition separation

Normal left/right pages no longer use matched geometry. They keep a fixed viewport and full-size photo layout. While dragging down, the photo follows the finger and reveals the grid. On release, a separate cached return-image layer starts at the exact dragged frame and animates to the current asset’s measured thumbnail frame. The image never fades; only the backdrop clears. The viewer closes after the return animation completes. This replaces the previous matched-geometry implementation, which interfered with page sizing.

Device regression checks: page repeatedly in both directions and verify each photo stays full size. Drag down slowly, reverse/cancel, then complete; verify the photo starts its return from the release position and lands in the current item’s slot. Repeat after browsing to an offscreen item. Check video controls, pinch, source-thumbnail visibility after close, Reduce Motion, and single-item deletion/restore.

## Viewer controls and continuous browsing

The viewer title, Done button, position/navigation controls, and item actions hide as soon as a downward return drag begins. Their layout space is retained, keeping the image frame stable; controls return when a short drag springs back.

Horizontal paging now commits the next ID on release and uses an interruptible spring over stable page IDs. There is no completion callback or animation lock disabling the next gesture. Detail index lookup is cached and rebuilt only when library data changes. Test rapid consecutive swipes and reversals, boundary bounce, navigation buttons, downward return after rapid paging, and delete/restore targeting the visible item. Actual phone timing remains a device validation step.

## Return-slot clipping and timing

The viewer keeps the same photo mounted while opening, dragging and returning. It scales the pager between the aspect-fit thumbnail and detail sizes and clips against the grid viewport at the thumbnail end. A missing destination or Reduce Motion uses a short closing fade.

On phone, close items in the first/last visible row, after paging beyond the original screen, and near the toolbar boundary. Verify no overlap-then-underlap, no extra final resizing/fade, and that short cancelled drags, continuous horizontal paging, and pinches still behave correctly. Physical timing and rendering remain device validation steps.

## Hide neighboring pages outside the photo viewport

The pager clips neighboring pages before scaling and moving the current photo and its overlays together. Downward distance drives the background and control fades. A short drag or upward reversal springs back into place.

On device, open portrait/landscape photos and video posters, page both directions, pinch, and check beneath the action buttons for leakage. Confirm short downward drags and completed returns still follow the finger without clipping the return animation.

## Full-window viewer and immediate collection data

The viewer is now a top-level sibling above the complete app layout, including its bottom safe-area/tab inset. It no longer inherits the collection’s reduced content area, which previously exposed real grid thumbnails under the viewer action buttons. The grid stays underneath for downward interactive return, without resizing or removing its tab inset.

Kept/Recently Removed order is precomputed when library/review data changes, and collection State starts with that snapshot in init rather than an empty array followed by onAppear reload. The first eight items of each collection get bounded local-only preview warmup; obsolete warmup requests are cancelled, and normal iCloud loading remains on demand.

Check the very bottom edge on a physical iPhone while viewing any item, and verify no grid or tab leaks through at rest. Drag down to reveal the grid intentionally, then complete/cancel. Open each collection repeatedly with large libraries and verify there is no initial empty-grid frame. Uncached/iCloud-only media can still take time to load; actual first-paint timing requires device validation.

## Explicit edge-to-edge viewer bounds

The viewer now receives explicit window dimensions including all safe-area insets, and is offset to the actual top-left window edge. Its black backdrop and photo-return layer therefore cover the bottom/home-indicator region as well as the content area. Viewer controls are padded back inside those insets. The underlying grid and floating-tab layout remain unchanged, preserving return-slot geometry.

Verify on a physical iPhone in portrait and landscape: at rest the viewer should cover the full window with no source thumbnails or tab visible below its actions. Downward dragging intentionally reveals the grid; returning completes at the measured thumbnail slot. Compilation and visual coverage still need Xcode/device validation.

## Sharp collection thumbnails

Kept/Recently Removed grid requests use each cell’s measured size multiplied by SwiftUI displayScale, so a 3× iPhone receives enough pixels. Visible requests use exact resizing and opportunistic delivery: quick previews may appear immediately, but the completed sharp result replaces them. Size changes trigger a new request.

Local fastFormat warmup is always preview-only, even if PhotoKit does not flag its image as degraded; it cannot fill the completed-render cache or skip a visible quality upgrade. Preview cache entries track whether they came from a completed quality request, so a large blurry preview cannot outrank a smaller sharp image. The final callback is displayed directly.

On phone, reopen both collections after updating/relaunching and inspect fine text and details. Test first-row warmup, scrolling into uncached rows, rotation, open/close detail, and iCloud media. A temporarily soft iCloud preview may remain while the original downloads; original low-resolution media cannot gain missing detail. Physical sharpness and iOS compilation require device/Xcode validation.

## Thumbnail opening animation and shake to undo

Opening an item animates an independent cached image from its grid slot to the viewer photo frame over 0.24 seconds, with a darkening backdrop. The stable full-size pager takes over only after this animation completes, keeping thumbnail geometry out of left/right browsing. Reduce Motion uses immediate display.

On the Swipe screen, shake the phone to undo the last successful card review or Favorites change. A single undo restores the prior app review decision/date, or the prior Photos favorite flag. For album saves, it removes only album membership newly added by that action and restores the item to its previous queue state; pre-existing album membership is preserved. A newly created album is left in Photos. Undo history is session-only and one level, and is cleared by collection restore/permanent-delete actions. It does not recover deleted originals; use Apple Photos Recently Deleted for those. Failed undo writes preserve history and show an error. An Undo Last Action menu button provides an alternative to shaking. Shake recognition is debounced and disabled during operations and modal viewers/pickers.

The compact card hint now includes “shake to undo.” Test Keep, Remove, Favorite, existing-album save (with/without prior membership), new-album save, shake twice, failed permission/write, and rapid gestures. In Simulator use Device → Shake when offered; verify physical motion on iPhone. Also test thumbnail opening, paging after opening, and return-to-slot without flicker. Cloud validation is static; iOS compilation, native shake delivery, and animation feel require Xcode/device testing.

## Left-edge back from collections

In the Kept or Recently Removed grid, drag right from the screen’s left edge to reveal All Photos beneath. Release after roughly one-third of the screen or with a rightward flick to return; a short/cancelled drag settles back into the collection. Ordinary drags starting inside the grid still select/scroll. The edge recognizer is off in All Photos and while an item viewer, album picker, or video player is open. A named Back to All Photos accessibility action is provided.

Validate on iPhone: slow commit, short cancel, flick commit, vertical motion at the edge, selecting/scrolling away from the edge, and open-item left/right browsing. Confirm no review decisions, selection records, or photo assets are changed by navigation. Native edge recognition/gesture conflicts require device testing.

## Native collection back navigation (replaces the custom edge gesture)

All Photos is now the root of a NavigationStack; Kept and Recently Removed are native destinations with their standard back button and interactive edge-pop gesture. The custom UIScreenEdgePanGestureRecognizer, per-frame offset state, completion thresholds, and recreated swipe-screen background have been removed. iOS controls progress, velocity, cancellation, and completion. Destination content uses its own stable section value so it does not switch to All Photos during an interactive pop.

The collection title now lives in the native navigation bar, with the existing three-dot menu at the right. The full-window individual-photo viewer remains above navigation and keeps its separate downward-to-thumbnail return behavior.

Test on iPhone: slow edge drag, direction reversal/cancel, quick edge flick, standard back button, root/menu/floating-tab navigation, grid scrolling and range selection, photo viewing/pinch/downward return, and Reduce Motion. This change uses the native transition, but actual feel and compilation cannot be verified in the Linux workspace.

## Collection back-swipe removed

The collection navigation stack/interactive edge-back feature has been removed at the user’s request. Kept and Recently Removed are selected directly from the menu again; use the floating Swipe tab or All Photos menu item to return. Grid titles remain visible, and the existing photo viewer, paging, pinch gestures, and photo-to-grid animations are unchanged.

## Immediate section switching

All Photos, Kept, and Recently Removed switch in an animation-disabled transaction from either the menu or floating Swipe tab. No content crossfade is requested. Card gestures, image opening/return, and selection-tray animations remain separate and unchanged.

## Kept albums, Favorites, and sharing

- Album creation trims surrounding whitespace, normalizes Unicode, and compares existing visible user-album names case-insensitively. “Trips” and “trips” are treated as the same name. Existing names are checked again immediately before requesting creation. Albums outside the app’s Photos access cannot be inspected; changes made concurrently in other apps are controlled by Photos.
- All album additions deduplicate the input asset identifiers and subtract existing album membership before submitting a Photos change request. Bulk selections containing already-added items add only missing items. Existing single-card album/undo behavior is preserved.
- Kept’s individual viewer shows a filled/outlined Favorites icon. Tap it or double-tap the image to change the actual Apple Photos favorite flag; the existing heart feedback confirms success. Paging refreshes the displayed status.
- Its album icon shows a checkmark when the item belongs to a user album. Tap to confirm removal from a single album; for multiple memberships, choose a specific album first. Removal leaves the original in Apple Photos and Kept, and updates the indicator. Read-only album removal fails visibly. With no memberships the icon opens the existing/new-album picker. Multiple-membership controls also offer Add to Another Album.
- In Kept’s grid, select one or more (or Select All), then use Album or Share in the action tray. The toolbar Share icon enters selection mode. Collection album additions leave items in Kept and do not rewrite their review timestamps.
- Individual Kept viewers also have Share. Photo/video resources are exported to unique app-owned temporary files, then passed to UIActivityViewController. The system offers AirDrop and supported installed app extensions according to device, connectivity, permissions, and content. AirDrop order/availability is controlled by iOS. Export errors show a message and do not present a partial batch. Temporary copies are cleaned up after sharing/cancelling; originals are untouched.

### Device validation

1. Create “Test Album”, then reject “test album”, “TEST ALBUM”, and surrounding-whitespace variants. Check whitespace-only names and an already-existing read-only album name.
2. Add an item twice, and a mixed bulk set containing existing members. Inspect Apple Photos: each asset should appear only once.
3. In Kept, toggle Favorites with the icon and double-tap; verify both icon and actual Apple Photos Favorites, then page to another item and back.
4. Add/remove a single membership and cancel its removal; verify originals stay in Kept and Apple Photos. Test multiple albums and read-only membership.
5. Use Select All in Kept and add to an existing/new album. Confirm selection remains valid and all items remain in Kept.
6. Share one photo, one video, and a mixed selection via AirDrop on physical devices and another installed sharing app. Test cancel, iCloud downloads, unavailable media, export failure, and file cleanup after dismissal.
7. Recheck sharp thumbnails, pinch, photo paging/open/return, favorite deletion protection, quick album swipes, and undo.

Linux source checks cannot establish PhotoKit behavior, AirDrop availability, or iOS compilation; these remain Xcode/device checks.

## Confirmed Favorites and compact action bars

Favorite icon rendering, double-tap toggling, undo, card badges, and delete protection now read one confirmed favorite-state map. A completed PhotoKit write updates that map before refreshing assets; an older PHAsset snapshot cannot immediately reverse the icon or the next toggle. Foreground refresh resynchronizes from Apple Photos so external changes can appear. Failed writes never publish a new favorite value.

Individual viewers now use a compact glass icon bar (return, favorite, album, share, delete in Kept; return/delete in Recently Removed), with a small position label. All icons retain 44-point tap targets and accessibility labels. Selected-item trays also use icons, reserving less grid space. The Kept header Share button appears only with a nonempty selection and directly shares those items; its row keeps a fixed minimum height to avoid shifting the grid on first selection.

Bulk album writes skip existing members and repeated input IDs. The picker reports “Already in [album]” when nothing new was needed, or counts added/already-present items for a mixed batch. Existing membership is never duplicated or removed by Add.

Regressions to check on iPhone: repeatedly double-tap and use the heart button, confirm the filled/outlined icon and Apple Photos Favorites agree, undo a favorite toggle, change Favorites in Apple Photos and return, test a denied write, inspect compact bars on small screens/VoiceOver, and check selection/Share visibility. Add a batch with existing members twice and verify counts and album contents. iOS compilation and real PhotoKit callback timing remain device checks.

## Animated Return to Swipe Queue in the item viewer

The single-item Return icon now slides the current photo out and advances within the open viewer. The Photos/app review state changes only after the 0.22-second slide completes. A captured next asset ID preserves the intended neighbor as the collection reorders; at the last item it uses the previous item. With no remaining items, the viewer shows a completion message and Done stays available. It no longer closes the viewer automatically. Applies to Kept and Recently Removed; album membership and Favorites remain unchanged.

Validate first/middle/last/only-item return, repeated returns, mixed photos/videos, opening from the middle of a large collection, and cancellation/permission changes while browsing. Confirm each restored item appears in All Photos after closing, item counts update, and no wrong-photo jump occurs. Reduce Motion skips the slide. Compilation/animation testing remains an Xcode/device step.

## Return confirmation preference and Settings tab

The floating bottom bar now contains Swipe and Settings. Settings → Confirmations → Return to Swipe Queue controls a persistent AppStorage preference that defaults to enabled.

Single-item Return, selected-item Return, and Return All show a count-aware confirmation sheet while enabled. “Don’t show next time” is saved only when the user confirms; cancelling or swiping the sheet away leaves items and the preference unchanged. After opting out, returns execute directly. Turning the Settings toggle back on restores the prompt. The photo viewer captures the confirmed item ID and waits until the sheet has dismissed before starting its existing slide-to-next animation. The setting never disables deletion confirmations or favorite protection.

Validate defaults on a fresh install, repeated confirmation, Cancel (with the opt-out switch on), confirm-and-opt-out, relaunch persistence, re-enable in Settings, all three Return paths, and multi-item counts. Verify returning in the viewer still animates to the next/previous item and handles an empty collection. Check the compact tab bar and large text. iOS compilation, AppStorage propagation across sheets, and modal/animation timing require Xcode/device validation.

## Return All confirmation preference

Return All uses Settings → Confirmations → Return to Swipe Queue, just like individual and selected-item returns. With the setting on (the default), it asks before proceeding; with it off, it returns immediately. The Kept/Recently Removed confirmation sheet also offers “Don’t show next time”; only confirming with that option selected changes the preference. Cancel never changes progress or the preference. Turning the setting back on restores the prompt for all return actions.

## Kept header and thumbnail favorites

The Kept header no longer includes Share, including during selection. Sharing remains in the selected-item bottom bar and individual viewer. Favorited Kept thumbnails show a small bottom-left heart badge, using the same confirmed Photos favorite state as the viewer. The badge stays clear of the selection/video indicator, does not intercept taps, and is included in the thumbnail’s accessibility value.

## Multiple-album manager and separate add confirmation

The Kept individual viewer now has one plain album icon that always opens the album manager. It lists Saved Albums (each with a confirmed, album-specific remove control), New Album, and Other Albums. The manager stays open after adding/removing so the same photo can be saved to multiple albums. Removing membership never deletes the original or removes membership from other albums. Read-only saved albums remain visible with removal disabled. Name collision checks remain case-insensitive.

Selection-toolbar album access is strictly add-only, even if just one item is selected. It shows New Album and existing editable Albums, without saved-membership lists or removal actions. Multiple-item calls cannot enable membership management. The existing add service subtracts current album members and deduplicates input IDs, so mixed selections skip already-present items and continue with the others; no removal request is made during addition.

Tapping an existing album opens Add to Album confirmation by default. Confirming with “Don’t show next time” disables future album-manager add prompts; Cancel does not change the preference or album contents. Settings → Albums → Confirm Adding to Album restores them. This preference is independent of Return-icon prompts and Return All, which uses the queue-return preference. New Album uses its explicit Create & Add confirmation. Existing swipe-up quick-save behavior is unchanged.

Album metadata for the manager loads off the main actor. Selection mode does not load individual membership details. Successful writes refresh the list and show a short notice; card-save flows still move the item to Kept and close as before.

Device validation: save a single Kept photo to A and B; confirm both memberships in Photos; remove A with confirmation and verify B/original/Kept remain; cancel removal; re-add A. Test readonly albums, case-insensitive name rejection, default/opt-out/cancel/re-enable add prompts, and independence from Return All. Select one/many/all items from the grid: verify add-only UI, add a mixed-existing batch to A, repeat it, and verify no duplicates or unintended removals. Xcode compilation and real PhotoKit/modal timing require device testing.

## Native Liquid Glass tabs and grouped confirmations

Swipe and Settings now use the system TabView/UITabBar rather than a custom HStack with manually colored selection backgrounds. On iOS 26+ built with Xcode 26+, the OS supplies its native Liquid Glass tab appearance, selection movement, and supported tab-bar gestures. Older iOS versions use their native tab bar. No custom UITabBarAppearance, material tint, animation-disabled tab selection transaction, or glass-opacity slider overrides the system. iOS controls adaptation to its Liquid Glass and accessibility settings; exact interaction/appearance depends on OS version and user settings.

The photo viewer remains above the entire TabView so tabs cannot leak through at rest. Native tab-bar safe areas position Swipe/Settings content; returning to Swipe still opens All Photos. Both saved confirmation preferences now appear in one Settings → Confirmations section: Return to Swipe Queue and Add to Album. Return All remains mandatory and independent of both toggles.

On device with iOS 26+, test tapping and supported bar-selection gestures, changing Liquid Glass preferences and Reduce Transparency/Reduce Motion, tab content/safe areas, small-screen layout, full-window photo viewing and thumbnail return, and persistence of both confirmation toggles. Build and native interaction checks require Xcode/iPhone; Linux cannot validate UIKit glass rendering.

## Photo information and actual Photos location editing

The individual viewer adds an Info button and a tappable place/date header; its existing return, Favorites, album, share, delete, pinch, and paging actions remain. Location names are reverse-geocoded from that asset’s actual coordinate and cached, never inferred from the device’s current position. Dates use the phone’s locale/time zone and relative formatting. Without GPS, the header says Photo/Video rather than inventing a place.

Information shows available filename, format, creation date, screenshot/Live Photo/panorama/video type, pixel dimensions, megapixels, video duration, accessible file size, and actual embedded camera/lens/exposure information. ImageIO reads properties without decoding the full bitmap. Video make/model is read from QuickTime metadata when present. Missing metadata is reported as unavailable; iCloud files may need to download when opening Info. Camera metadata is not fetched just to open/page photos.

Add/Change Location searches MapKit for a typed place, shows the chosen map/address, and requires Save Location to Photo. It uses PHAssetChangeRequest.location on the existing Photos asset, so Photos/iCloud library location is changed rather than saved only in the app. It does not request current-device location access. A successful write updates the app’s confirmed location snapshot before refreshing; failed writes leave the prior location intact. This does not promise rewriting EXIF bytes in the untouched original file.

Caption, keywords, and star-rating editors are intentionally omitted, following the user’s choice of supported real-Photos operations only. Public iOS PhotoKit does not expose setters for those Apple Photos database fields; app-only substitutes or modified copies have not been added. Public reference: https://developer.apple.com/documentation/photos/phassetchangerequest and https://developer.apple.com/documentation/photos/phassetchangerequest/location .

Device validation: inspect a screenshot, iPhone camera photo, imported photo with no EXIF, local video, and iCloud item. Compare actual metadata with Apple Photos. Open Info via both header and icon; search/select/save a place and verify the location in Apple Photos and after relaunch. Test denied write/read-only assets, offline search, cancelled selection, rapid photo paging/geocoder cancellation, and existing photo actions. UIKit/PhotoKit compilation and real maps/geocoding need Mac/iPhone validation.

## Responsive runtime startup

Initialization no longer reads Photos or deserializes review history on the main actor. Startup first loads preferences on a worker, fetches at most 64 recent assets for an early swipe queue, then performs full metadata enumeration, partitioning, and review-date sorting on background workers. Loading states distinguish an unfinished scan from an empty library. Collection bulk controls are not exposed over a partial initial snapshot.

Generation and review-revision checks reject stale scan/index results if actions occur while loading. Confirmed favorite/location overrides are cleared on foreground resync only if no newer local metadata write occurred during that read. Foreground refresh is triggered after an actual background transition, not every temporary inactive/active callback.

Each review mutation updates affected items incrementally rather than sorting the full library again. The common first-card swipe removes the queue head directly; restores insert by source order and collection items insert by review-date order. Favorite/location/album writes update confirmed state and the review revision without rescanning the library. Known successful deletions remove those IDs locally. History snapshots persist through a serial utility queue in order; entering background drains pending writes.

Thumbnail warmup now runs only for the opened collection’s first eight items, instead of 16 hidden collection images on every launch and card action. Info/Map/EXIF loading remains on demand.

Validate cold launch with small and large real libraries, local/iCloud-only first cards, denied/limited access, early swipes during initial loading, opening collections while indexing, rapid decisions then background/relaunch, favorite/location edits during foreground refresh, undo, bulk restore/delete, and review ordering/persistence. Reference ordering checks compare incremental updates with a full-rebuild oracle over 1,200 mixed batches. These are correctness checks, not iPhone performance measurements. Measure icon-tap-to-first-card and responsiveness on a physical device; no startup timing or iOS compilation has been verified in Linux.

## Bounded startup queries (replaces the previous full background scan)

Startup no longer follows the first cards with a full-library fetch/enumeration. A PhotoLibraryPager actor caps the first Photos query at 128 records, materializes at most 128 per read, and expands the query prefix only when fewer than 12 queued items remain. Already-reviewed IDs are skipped rather than retained by the swipe queue. Reads yield between chunks. Prefix expansion anchors to the last scanned asset and handles deletion of that anchor safely; successful deletions are excluded from stale queued pages.

Kept/Recently Removed fetch only their persisted reviewed identifiers in 128-ID chunks when that section is explicitly opened. Leaving a section cancels its incomplete load. Bulk operations remain hidden until that collection has its complete reviewed snapshot. Restored items keep creation-date ordering in the loaded queue; no photo/image/file metadata download is started merely to populate the complete library at launch. Photos access and the initial small metadata query still depend on the system, so device startup latency is not guaranteed by these changes.

Info is now explicitly labeled on the main swipe card next to Album as well as at the top of the individual viewer. Both routes open the same real-metadata/location sheet; EXIF/file downloads and geocoding remain on demand.

Test cold launch with a large library and with most recent items already reviewed. Confirm Settings and buttons remain responsive while the queue finds more items. Swipe beyond 128/256 records, restore old items, permanently delete items near a page boundary, open/cancel large collection loads, and verify Return All contains every reviewed item. Reference pagination checks cover empty/exact-boundary/5,000-item libraries, multi-page continuation, and deleted anchors. These are algorithm checks, not iPhone timing measurements. If a stall persists, pause in Xcode while it is stuck and capture the main-thread stack; it is needed to identify the remaining device-specific blocking call.

## Capturing a startup freeze in Xcode

Debug builds enable `DEBUG` and emit `[PhotoCleaner Startup]` timing messages for app initialization, scene state, history loading, the initial Photos query, first-page publication, and image-manager initialization. A serial utility timer sends one outstanding main-queue probe while active. It reports an unanswered probe after two seconds and recovery; it never queues repeated probes behind a blocked UI. This detects a stall, not its cause. Pausing in the debugger also produces a stall report. Release builds omit the probe and logging. Logs do not include asset identifiers, filenames, or locations.

Run with Xcode’s Run button. While the app is unresponsive, choose Debug → Pause, open the Debug navigator (⌘7), select Thread 1, and copy its call stack. Alternatively, use `thread backtrace all` in Xcode’s debugger console after pausing. Include the Startup messages and whether stopping Xcode and launching the installed app from the iPhone Home Screen reproduces the delay. This distinguishes debugger-related delays from an app stall. PointerUI, context-menu, and layer-animation warnings alone do not identify the blocking call. These diagnostics are not a verified fix for the reported multi-minute startup stall; reproduction and stack capture require Mac/iPhone.

## Photo-information controls

The Swipe screen shows only a compact Info icon inside the front card’s bottom-right corner; it has no place/date row above the deck. The Album control stays at bottom-left. Info opens the existing information/location sheet for that card. Kept individual viewers use only the tappable, centered place/date pill to open information, without a separate Info icon; Done remains at the left. Recently Removed retains its separate Info control. Glass surfaces use the existing native iOS 26 modifier with a material fallback.

Validate card Info taps versus drag/pinch/double-tap, current-photo details after paging, long place names, large text, and small-screen layout on iPhone. Source routes were reviewed; Linux cannot compile SwiftUI or validate native appearance.

## Collection tab and album browsing

The native tab bar now includes Collection between Swipe and Settings. Collection lists user-created Photos albums under Albums and public smart albums under From Photos, sorted by localized title. Albums available under the current Photos authorization are shown; private/restricted albums that PhotoKit does not expose cannot be listed. Limited access can show fewer albums/items. Allow Access and Open Settings actions handle missing permission.

Opening an album shows a three-column photo/video grid, newest first, with favorite heart badges and video indicators. Album reads occur on an actor in 64-record pages, triggered by scrolling; only visible cells request thumbnails. The album list loads on selecting Collection, with its metadata query on a detached worker, so hidden Collection content does not enumerate Photos during Swipe launch. Pull to refresh updates album lists or contents. Album browsing does not alter Kept/Removed decisions.

A thumbnail opens a preview with a tappable place/date Info header, actual Photos favorite toggle (also double-tap), and video playback with Done. Confirmed favorite state updates the grid heart immediately. Existing cleaner sections retain their behavior.

Source review checks cover tab registration, background-query boundaries, bounded page reads, pagination triggers, and favorite-state routes. Mac/iPhone validation is still required: build, cold launch without Collection work, navigate/return from albums, scroll beyond 64/128 items, empty/large albums, videos, favorite/unfavorite updates, pull refresh after changes in Photos, and denied/limited/full access. No iOS compilation or runtime performance measurement is available in Linux.

## Horizontal Collection sections

Collection now shows Albums and From Photos as separate horizontally scrolling rows of rounded photo-cover cards. Tapping either section title/chevron opens that group's complete vertical album list; both the cards and list rows open the existing paged album photo grid, including favorite badges. Covers use one asset query per visible album on an actor, a 128-entry metadata cache, and the existing cancellable thumbnail loader. Pull-to-refresh creates a new cover-cache revision so changed album covers update. Empty sections and albums have placeholders; long titles wrap to two lines.

The protected Hidden album is excluded from this browser. This app does not implement unlocking Hidden or access to Apple Photos Recently Deleted; the Collection footer directs users to Apple Photos for those. The cleaner's Recently Removed section remains its own staged review history, not Apple's Recently Deleted album.

Validation: reviewed navigation destinations, horizontal/vertical scroll configuration, bounded background cover queries, cache invalidation, cancellation, and retained favorite badges; `git diff --check` passes. Xcode build and device interaction remain unverified in Linux. On iPhone, test both horizontal rows, both title-to-list routes, back navigation, empty/long-named albums, cover refresh, limited Photos access, large album paging, and photo/video previews.

## Utilities and exact duplicate-photo scan

Collection → Utilities contains Favorites, Kept, Recently Removed, and Similar Shots. Favorites moves from From Photos into Utilities. Kept/Recently Removed move from the Swipe menu into the Collection navigation stack, reusing the complete existing collection browser and full-window detail viewer. The inspected collection is tracked separately from the Swipe section so the viewer's paging, action policies, and thumbnail-return route use the correct collection. Selection actions, preference-controlled Return All and mandatory Delete All confirmations, favorites protection, share/album actions, and persisted review history remain unchanged. Swipe's menu retains All Photos and Undo; its completion message points to Utilities.

Similar Shots groups visually similar local photos, including the still previews of Live Photos, using thumbnail fingerprints and Vision feature prints. Preparation is automatic after the initial UI is ready and eight quiet seconds have elapsed. Opening the page restores saved matches; it never starts or awaits an analysis pass. The first-ever results still require background preparation. New and partial matches are cached, while original photos, albums, and review decisions remain unchanged. iCloud-only previews unavailable locally are skipped rather than downloaded.

Stop, navigation away, or leaving the active scene cancels the scan and its current PhotoKit data request. A lock coordinates stream updates, completion, and cancellation, taking/clearing the continuation under the lock and resuming outside it. A scan generation rejects late progress/results after cancellation or restart. Incomplete/cancelled scans do not present complete duplicate results; final counts are delivered with results. Previewing doesn't alter original files; user-initiated favorite toggles use the existing Photos operation.

Reviewed source routes, worker isolation, resource cancellation/continuation ownership, skipped-item policies, generation guards, and `git diff --check`. No Swift/iOS build or PhotoKit execution can run in this Linux environment. On device, verify Utilities navigation, Kept/Removed single+multi-selection and bulk actions, detail paging/return animation, tab switches and foreground refresh during collection loading, empty/full/limited Favorites, and unchanged startup. For duplicate validation, import two byte-identical copies and one different image, test zero/one-item libraries, cloud-only originals, Live Photos, edits/RAW+JPEG, Stop/restart/back/background, large originals, and favorite changes from a result preview. Similar-looking images with different file bytes are intentionally not grouped.

## On This Day and the previous-album hint

Swipe now has All Photos / On This Day controls. On This Day shows photos and videos with today's Gregorian month/day across all capture years, using the phone's local time zone. Its review history is keyed by the current review year/month/day and asset identifier, independently of All Photos decisions. Reviewing a card records that day's progress and still performs its normal Kept/Recently Removed/album action. Previously kept or staged items can therefore appear in this mode. Favorite protection and real-deletion policies remain in effect. Returning to this mode or relaunching keeps completed items hidden for that year/date; new matching identifiers remain eligible. A new day has its own queue, and the same date next year reviews all matching accessible originals again. Permanently deleted assets cannot reappear. Previous-year day histories are pruned on refresh.

The empty state distinguishes no matching media from All done for today, with Check Again. PhotoKit change notifications are debounced and refresh the active On This Day queue only after a drag, favorite update, undo, album picker, Info, or playback is idle. Date/significant-time notifications and background-to-foreground refresh handle midnight, changed time zones, and year rollover. The queue uses bounded background earliest/latest date lookups to construct capture-year day ranges, then reuses 128-record paging on that date predicate; it does not enumerate the full library on the main thread. All Photos keeps its original eligibility policy. Day marks persist with normal review snapshots on the serial queue; undo restores both the prior global decision and prior day mark, and explicit Return to Queue can restore eligibility in the active day mode.

The saved album was not being restored during paged startup. It now resolves on a worker before cards are published, so the upward-drag badge can say Add to [album name] immediately. Successful album saves persist the destination; swipe-up validates and reuses it without opening the picker. Only no saved album, a deleted album, or a destination without add permission falls back to choosing an album. Long names continue to truncate within the card. Downward swipe always opens the chooser.

Foundation-only policies are in OnThisDay.swift, registered in the Xcode source build phase. Run `swift test` from the repository on a Mac/Swift-equipped machine for policy coverage: month/day matching across years, same-year completion, new imports, next-year reset, new-day isolation, persisted-history roundtrip, half-open day boundaries, leap days, Tokyo vs UTC, and 23/25-hour DST days. This command was attempted in Cloud and could not run (`swift: command not found`); iOS compilation and all device behavior remain unverified here. `git diff --check` passes.

Device validation: switch modes during loading; complete/reopen/relaunch an On This Day queue; import a new matching image/video; verify other dates are excluded; test date/year rollover while idle and during a picker or animation; undo a review whose prior state was Kept/Removed; cancel/fail album saves without marking reviewed; return items from Utilities; check denied/limited Photos permissions and iCloud originals. Save to a named album, relaunch, drag/release upward, verify hint and actual destination, then delete that album externally and verify fallback. Confirm All Photos startup/responsiveness and existing collection actions.

## Current-card year and session-only album reuse

On This Day's subtitle now shows the current card's capture year, for example December 10 · 2022, and updates as cards change. Loading/finished states use the current review year. Matching and annual review progress still span capture years as before.

Album reuse is now deliberately session-only, replacing the persisted-album behavior described above. PhotoLibrary begins each new process with no album identifier; the legacy UserDefaults album entry is no longer read or written. The first swipe-up opens the chooser. A successful album save records the destination in memory, and later upward swipes in that session reuse it and show Add to [album]. Ordinary tab changes, mode changes, and background/foreground transitions retain it. Closing the app from Recents and reopening starts without a destination again. A cancelled/failed save does not establish a destination, and a deleted/non-writable album falls back to the chooser.

Validation: reviewed identifier ownership and all add/create/reuse call sites; `git diff --check` passes. No new tests are needed for the simple UI text change; device checks are still required for lifecycle behavior: fresh launch → swipe up → cancel → swipe up still asks; save to A → swipe up reuses A; background/return retains A; force quit/relaunch asks again; save to B uses B; deleting B falls back. Check the year label on successive cards from different years and the finished state. iOS compilation/runtime cannot be verified in this Linux workspace.

## Date Rewind and a scalable mode chooser

The user-facing On This Day name is now Date Rewind. Internal annual-review identifiers and stored day-progress keys retain their existing values, so renaming does not reset review progress. Date Rewind's description explains revisiting the current date across capture years; its header still shows the current photo's actual year.

The segmented All Photos/On This Day control has been replaced by one compact current-mode button beside the Swipe title. Tapping it opens a native medium/large sheet with a scrollable list of modes, descriptions, icons, selected-state checkmarks, and Done. Both current modes come from SwipeReviewMode.allCases, allowing future modes to occupy list rows instead of crowding the main screen. Selecting a different mode closes the sheet and resets the card's transient drag/zoom/heart state; choosing the existing mode or dismissing leaves the queue intact. Swipe's options menu offers the same chooser alongside Undo. Every Swipe mode shows the current photo’s local capture date under Swipe. Week Rewind adds the seven-day range in parentheses, wrapping below the capture date when needed.

Gesture/mode selection guards prevent switching mid-drag, pinch, or save; shake undo and automatic queue refresh wait while the chooser is open. Source and whitespace review completed. UIKit layout, sheet interaction, Dynamic Type, VoiceOver, selecting/dismissing both modes, retained annual progress, and session-only album reuse require Xcode/iPhone verification; this environment has no Swift/iOS toolchain.

## Week Rewind

Week Rewind shows the previous seven complete local calendar days, excluding today. December 10, 2026 means December 3–9, 2026. Its header and completion screen show the localized date range. A half-open background PhotoKit query uses midnight seven calendar days before today through midnight today, preserving DST and year boundaries; no current-day or other-year photos are included.

Week review marks are keyed by the asset's capture day plus /week, separately from Date Rewind's unchanged annual keys. Reviewed IDs remain finished when the seven-day window advances and still contains those photos; newly imported IDs remain eligible. Week history outside the window is pruned, while marks from late December are retained during January when still in range. Existing undo, Return to Queue, Photos notifications, day/time-zone changes, completion, and all swipe actions use the shared mode eligibility. Existing experimental exact-seven-days-ago history keys don't suppress unrelated photo IDs in the corrected range.

Policy tests now cover all seven included dates, exclusion of today/outside dates/other years, half-open boundaries, new imports, overlapping-day progress, independent modes, retained January marks vs expired history, leap days, and 167/169-hour DST weeks. `swift test` was attempted but cannot execute here (`swift: command not found`); `git diff --check` passes. Validate in Xcode/iPhone: date range and cards, complete/reopen/relaunch, new imports, next-day overlap, undo/return, year/time-zone rollover, and existing actions.

## Hold to play Live Photos throughout the app

The shared AssetThumbnail renderer now supports press-and-hold Live Photo playback in swipe cards (all modes), Kept/Recently Removed grids and individual viewers, album/Favorites grids, album previews, and other photo previews. The separate cropped album-cover renderer supports it too. Live items show a livephoto badge where the shared renderer is used. Selection-mode review thumbnails and transition-only images disable playback so selection and geometry return animations retain their roles.

A native PHLivePhotoView and high-quality PhotoKit live request are created only after a deliberate stationary 350 ms hold. Until motion is ready, the cached still remains visible with a loading indicator; an unavailable/offline item shows a quiet message during the hold. iCloud access is enabled only for that user-triggered request. Release/cancellation, disabling playback, removal from the window, dismantling, or app inactivity cancels the request and releases the native player/motion. Generation checks reject late callbacks; final callbacks are consumed once. No automatic Live Photo preload or playback is added to startup or scrolling. Native playback includes sound subject to system behavior.

A stationary recognized hold consumes a tap; movement before recognition lets normal swipe/scroll gestures proceed. Two-finger native pinch/pan recognizers can coexist, with card/detail playback disabled during active zoom. UI interaction has been source-reviewed only; Linux cannot compile PhotosUI or validate gesture arbitration. Device validation must cover holding/releasing local and iCloud Live Photos in each section and on album covers, quick taps/double-tap Favorites, horizontal card/viewer paging, scrolling, two-finger zoom, selection painting, returning-to-thumbnail animations, rapid navigation/backgrounding while loading, and unavailable motion resources.

## Grouped swipe modes and media filters

The chooser is now a scrollable card grid grouped under Browse and Revisit, opened from the same single compact mode button on Swipe. Browse contains All Photos, Photos, Videos, and Screen Captures; Revisit contains Date Rewind and Week Rewind. Tiles show icons, descriptions, selected checkmarks, and borders. Normal text sizes use adaptive columns; accessibility text sizes use a single column with wrapping descriptions. The sheet opens large to expose the categories instead of presenting a growing menu/list or more tabs.

Photos includes still and Live Photos (and screenshots); Videos includes ordinary videos and screen recordings; Screen Captures includes screenshots plus screen recordings. Type filters share the existing global reviewed state with All Photos, so changing Browse modes doesn't resurface completed items. Date modes retain their independent review histories. Photos/Videos narrow the worker query by mediaType. Screen Captures checks public PHAsset screenshot/recording subtype flags on the worker in bounded pages; it does not infer from filenames or rely on undocumented predicate aliases. Sparse matches may need multiple metadata pages, with cancellation/yields and an interactive mode chooser while loading. Media eligibility is also checked for restores/undo, preventing an incompatible item from entering the selected queue. Matching-media availability is tracked across later pages for accurate completion/empty states.

The recording subtype was checked against public SDK 26 PhotosTypes.h (PHAssetMediaSubtypeVideoScreenRecording, 1 << 19, available iOS 13+). A compatibility branch uses that public value with older compiler/SDK headers. Reference inspected: https://github.com/xybp888/iOS-SDKs/blob/master/iPhoneOS26.0.sdk/System/Library/Frameworks/Photos.framework/Headers/PhotosTypes.h . Items need Photos' screen-capture metadata to appear in Screen Captures; imported copies that lose the flag cannot be reliably classified from appearance alone.

Filtered modes refresh for library changes and when returning to Swipe, using the existing debounce/idle guards; they show Check Again and appropriate empty/completed states. The default All Photos notification behavior is preserved. Live-photo holding and video playback remain the shared renderers/actions.

Added Foundation policy tests for photo/video/other classification, Live-compatible image inclusion, screenshots and recordings, invalid type/flag combinations, and Browse modes not generating dated-history keys. `swift test` was attempted but is unavailable in Cloud (`swift: command not found`); `git diff --check` passes. Xcode/device validation remains required: all six tiles, small screens/Dynamic Type/VoiceOver, media membership with actual screenshots and recordings, Live holding, video playback, sparse/large capture libraries and cancellation, completing a mode then switching Browse modes, new imports, undo/return with a different active filter, and unchanged rewind ranges/history.

## Selection and media actions across Collection

Album contents (user albums, From Photos smart albums, and Favorites) and Similar Shots now have Select/Cancel and multi-item checkmarks. Selection mode reserves a stable bottom action area, shows the selected count, and offers compact Share, Albums, and Delete icons. Empty selections disable the icons. These new grids support tap selection; the existing Kept/Recently Removed paint-selection behavior is unchanged. Live Photo holds are disabled while selecting. Duplicate selections can span groups; removing copies drops groups that no longer contain duplicates and clears selections for items no longer displayed. Cancel remains available after the last item/group is removed.

Their individual previews retain Favorite/double-tap, place/date Info, Live Photo holding, and video playback, and now add Share, Albums, and Delete. Single-photo Albums manages memberships; grid selections use add-only mode even for one selected item, preserving duplicate-skipping, album-name validation, and confirmation preferences. Closing an album manager or photo preview reconciles membership on the worker without resetting the loaded grid or scroll position, including unfavoriting from Favorites and removing a photo from the album being viewed.

A shared action bar presents existing native share export/activity UI, the album manager, mandatory delete confirmation, busy states, and errors. It disables mutating/navigation controls while preparing an export, deleting, or showing a modal. Delete uses freshly fetched candidates in bounded background ID batches, rejects the entire request if any current/confirmed favorite or non-deletable item is present, and changes local state only after successful Photos completion. This deletes from Apple Photos (Recently Deleted), not just album membership. Failed/cancelled requests preserve selection and library history. The old reviewed-only delete entry point retains its collection restriction and calls the same protected implementation.

Deletion revisions track affected IDs so open/paged galleries remove deleted items, including coalesced events, without resurrecting stale pager entries. Refresh starts a new pager so externally restored assets can be fetched again. A photo-preview delete closes the preview; the parent grid updates through the shared deletion event. Both already-missing and newly deleted requested IDs are cleaned up locally.

The swipe card adds Share beside Album at bottom-left, keeping Info bottom-right. It uses the existing native share sheet, reports preparation/errors, and pauses card gestures, mode switching, Live playback, and automatic refresh while sharing; it never calls decide or advances review progress. Temporary exports are cleaned on share-sheet dismissal. Sharing retains the existing exporter behavior (photo/video files; a Live Photo exports its still photo rather than a reconstructed Live Photo object).

Validation: reviewed single/multiple entry points, selection persistence, modal/busy guards, revision cleanup and pager exclusions, read-only/favorite rejection, and share-without-review behavior; `git diff --check` passes. This Linux environment cannot compile or exercise PhotoKit/UIKit. Device testing remains required: all collection sources, empty/single/multiple selections, cross-group duplicates, deleting last visible items, favorite/read-only/mixed deletion blocks, cancelling app and system delete prompts, share completion/cancellation/iCloud errors, album creation/add/remove/mixed membership, returning from preview after unfavoriting, pagination after deletes, restored assets after refresh, Live holding vs selection, and swipe-card share returning to the same review state.

## Album removal choices, album management, and two-tab navigation

In an editable user album, the trash control now offers Remove from Album and Delete from Apple Photos for both grid selections and the single-photo preview. Remove changes only that source album's membership, keeps the originals/favorite state/other memberships/review decisions, and removes those rows immediately; a preview removed from its source closes back to that grid. Delete retains the existing mandatory choice/confirmation, global deletion bookkeeping, and favorite protection. Read-only/system smart albums don't offer unsupported membership removal. Membership writes re-resolve the album and selected IDs on a worker, skip already-absent members, and commit through PHAssetCollectionChangeRequest.removeAssets.

Holding a user album's cover card or vertical-list row opens native Rename Album / Delete Album context actions where Photos permits them. Rename uses a focused editor, trims whitespace, rejects empty or case-insensitive/Unicode-normalized duplicate user-album names, and writes the real Photos album title. Album deletion offers two confirmed choices: Delete Album Only retains original photos/videos; Delete Album & Photos deletes the accessible album members from Apple Photos (including their membership in other albums) and the album in one Photos transaction. Favorites and items that Photos does not permit deleting block the combined operation before any changes. Fetching album contents runs off the main actor and includes every accessible page, rather than only loaded thumbnails. Successful deletion updates review queues and gallery deletion revisions. These are real Apple Photos edits, not app-only labels. Deleting the session's repeat-album destination clears it; renaming it refreshes the swipe-up name. Album revisions refresh root/list snapshots and covers after add/remove/create/rename/delete, with cancellation/generation guards to reject stale reloads; Photos change notifications also refresh these lists. Album covers dedicate long press to their context menu; actual Live Photo thumbnails and viewers retain hold-to-play.

Settings is now a root-presented sheet opened through matching three-dot glass menus on Swipe and Collection. The Settings tab and the Swipe Modes entry in the three-dot menu are removed. The compact current-mode button still opens the grouped mode grid. Existing confirmation preferences and mandatory Return All/delete prompts are preserved. The tab bar now contains only Swipe and Collection with native labels/icons, mint selection tint, and system tab selection/Liquid Glass animation. No custom tab-bar appearance or selection overlay replaces the native interaction. Header titles and menu controls align; native Back navigation remains visible in child album/list/utility routes. On iOS 26+ the header menu/mode controls use interactive system glass; older versions retain the material fallback. OS glass/accessibility settings continue to govern native behavior.

Validation: whitespace/source review and tree-sitter Swift syntax comparison find no new parser issues versus HEAD (three unchanged baseline grammar limitations); all standalone policies/tests parse without issues. No Swift compiler/iOS SDK is available here, so this does not establish an Xcode build or runtime behavior. Device checks: single/multi remove vs delete and cancel; originals/other albums/favorites retained after removal; protected deletion; real Photos rename and album deletion; duplicate/empty/case-only names; read-only/system albums; removal/deletion of the last item; updated cover/name/list ordering; resetting/renaming the repeat-album destination; force-hold menu vs tap navigation; Live holding inside albums; Settings from both tabs and persisted toggles; native tab selection/drag/glass behavior under system accessibility settings; child Back controls and full-window photo return animations.

## Add Photos from an album's hold menu

Editable album cover/list context menus now include Add Photos above Rename Album and Delete Album. It opens an in-app, paged, multi-selection picker showing all accessible photos/videos (including Live Photos and Kept items) except IDs staged in this app's Recently Removed section. This uses the public Photos-backed gallery rather than PHPicker, whose filters cannot exclude arbitrary app-managed IDs. Limited Photos permissions still restrict available items; Hidden/Apple Recently Deleted remain governed by Photos access.

The initial Recently Removed ID set is built on a worker after review preferences load; page reads exclude those IDs, and current review decisions are checked again before displaying and saving. New app deletion/review events remove stale rows and deselect them. Selecting doesn't alter review state. Add writes memberships to the actual Photos album, retains Live/video originals, skips existing members/repeated IDs, and shows added/already-there feedback. Cancel performs no membership write. Stale/deleted/read-only destinations report an error while retaining the picker selection. Successful adds update covers/list metadata through the existing album revision and record the session's repeat destination.

The shared metadata pager supports album or all-library queries in 64-record pages. It yields through excluded batches, and pending rows are retained if a footer task is cancelled merely because it scrolled away, preventing skipped pages. Closing the picker stops further reads. Live Photo motion is still loaded only on hold. Existing album add membership checks now run on a worker, use selected-ID membership lookups instead of enumerating large albums on the main actor, and preserve single-review undo behavior.

Validation: reviewed both hold-menu entry points, exclusions (including persisted staged IDs not yet loaded in the Removed grid), callback/selection lifetimes, duplicate skipping, original-asset writes, and pagination/cancellation. Whitespace checks pass; syntax comparison reports no new Swift-parser issues versus the unchanged baseline grammar limitations. Swift/iOS compilation and runtime remain unavailable here. On iPhone test pending+Kept+Recently Removed visibility, limited access, empty/all-excluded libraries, more than 64 items, mixed photo/Live/video selection, hold vs tap, selecting/deselecting across pages, mixed already-present items, Cancel, failed saves, actual Photos membership, and updated album covers without changing swipe review progress.

## Drag selection throughout, explicit album options, and All Photos library

All newly introduced photo grids now use the same range-paint interaction: user albums, From Photos, Favorites, All Photos, Similar Shots (across groups), and the Add Photos picker. Tap Select in browsing grids, then start a sideways drag across items; the Add Photos picker is already in selection mode. Moving vertically before anchoring still scrolls. Selection/deselection reversals restore the original mixed selection, and appended pages retain the active range. Cell frames update selection during edge scrolling. Existing Kept/Recently Removed paint selection is retained. Live Photo holds are disabled in the Add Photos selection grid to avoid competing with selection.

The shared native edge scroller now also resolves a nearby vertical UIScrollView when SwiftUI places a background marker beside, rather than inside, the scroll view. Resolution is cached for the gesture, with the existing ancestor fast path preserved. Grid action bars show Share/Album/Delete only when at least one item is selected; selection mode reserves space to prevent layout jumps while no icons are visible. Single-photo viewers retain actions for their displayed photo, and the swipe card retains its explicitly requested Share button.

Album cards and vertical album rows now use separate Button navigation and high-priority stationary hold gestures instead of attaching contextMenu to NavigationLink. A hold opens an explicit Album Options sheet containing Add Photos, Rename Album, and Delete Album; unsupported actions are disabled for system/read-only collections. Accessibility also exposes Album options. Selecting an action queues it until the options sheet's onDismiss, then presents the picker/editor/delete confirmation, preventing competing presentations. Tap still opens album contents. The existing Photos-backed operations and Recently Removed exclusion in Add Photos are retained.

Collection → Utilities now includes All Photos. It opens the paged library grid (Kept and unreviewed accessible photos/videos, with this app's Recently Removed kept separate), independent of the Swipe queue/mode, with tap-to-view, Live holding, drag selection, and the shared media actions. It waits for persisted review state before showing initial records and rechecks staged-removal eligibility on subsequent reads/updates. In-flight pages are retained when a preview temporarily covers a grid so consumed cursor positions do not skip media.

Added Foundation range-selection tests for additive ranges, restoring mixed selection on reversal, deselecting ranges, crossing the anchor, appended pages, and invalid endpoints. `swift test` was attempted but remains unavailable (`swift: command not found`). Whitespace checks and Swift syntax comparison show no new parser findings; this is not an iOS build/runtime verification. Device validation: tap Select/drag/reverse/deselect in every grid and picker, auto-scroll both edges across new pages/groups, ordinary scrolling and Live hold outside selection, action hiding at zero selection, deletion/selection reset, All Photos navigation/previews and Removed exclusion, album tap vs hold in both cover/list layouts, options cancellation and every follow-up operation, and read-only options.


Album deletion checks: on a disposable test album, cancel both choices; delete an empty album; use Delete Album Only and confirm originals remain in Photos/other albums; use Delete Album & Photos with photos/videos across multiple pages and confirm they leave the library and other albums (Apple Photos may retain them in Recently Deleted). Include a favorite and confirm the entire combined operation is blocked. Check limited access and read-only albums, and confirm failed changes leave local queues unchanged. Source syntax/whitespace checks were performed in Linux; an Xcode build and device checks are still required.

### App language

Settings → Language offers System Language (the default), English, မြန်မာ, 日本語, and 简体中文 (Simplified Chinese). The choice persists and changes app text immediately without recreating the photo library or resetting review progress. System Language follows the device's first preferred language: English, Myanmar, Japanese, and Chinese resolve to the corresponding app translation; any other language falls back to English. All Chinese regional/script preferences currently use the Simplified Chinese translation.

Localizable.xcstrings contains all four translations for app labels, confirmation/error messages, swipe hints, accessibility actions, and interpolated messages. Stable review-state/raw enum keys stay English internally so switching language preserves existing review data. Album names, filenames, camera metadata and place names remain user/system data. Date labels use the selected app locale. InfoPlist.xcstrings localizes the Photos permission explanation; iOS owns permission prompts and share-sheet/system UI language.

Validation: catalog checks verify all four languages have nonempty values and matching interpolation placeholders; syntax checks find only the existing ContentView parser limitations. Language policy tests cover regional identifiers, unsupported system languages, invalid saved preferences, explicit overrides, and preserving user text containing percent signs. This Linux environment has no Swift compiler/iOS SDK, so these tests still need to run on a Mac (`swift test`) and the app needs an Xcode build. Device checks: change every language with Settings open, inspect swipe modes/Collection/album choices/deletion confirmations/Info, relaunch to verify persistence, return to System Language, test an unsupported device language, and check Myanmar text wrapping at large text sizes.


### Landscape and video playback

Both Debug and Release now allow portrait, landscape left, and landscape right on iPhone. The swipe screen uses compact root titles and a side-by-side card/hints layout in compact vertical space; card height follows the available space instead of imposing a portrait minimum. Photos permission copy scrolls when space is short. Existing gallery grids/lists remain scrollable and photo viewers keep their safe-area layout.

Every video entry point (Swipe, Kept/Recently Removed, and album/utility photo viewers) presents the same full-screen AVPlayerViewController surface. The native player fills the window, preserves the video aspect ratio, and supplies standard playback/seek controls. The same AVPlayer/controller survives size changes so rotation does not intentionally reload or restart playback. A localized close control stays available while loading and playing; dismissal pauses/releases the player. Full-screen playback hides the status bar and requests hidden system overlays.

Validation: source syntax comparison finds no new issues beyond the three existing parser limitations; whitespace checks pass. Structural checks confirm both build configurations include both landscape directions and all three player routes use full-screen covers. This Linux environment lacks Swift/Xcode, so build and device behavior still need verification. On an iPhone with Portrait Orientation Lock disabled: rotate both ways on Swipe/Collection/Settings and in each photo viewer; verify all four languages fit, test permission/empty states, and play videos from every entry point. Rotate during loading, playback and pause, verify playhead continuity, seeking, close/reopen, long/portrait clips without cropping, notched safe areas, and iCloud failures. Return to portrait and confirm selection/review progress remain intact.

### Rotation continuity

The swipe stage now keeps one card subtree and one hints subtree through both orientations. A custom Layout measures translated hint height, centers the portrait composition, and places the same views side by side in landscape. A short smooth layout animation applies only when the compact size class changes and is omitted with Reduce Motion; no fade or view identity change is used for rotation. Photo galleries use adaptive columns with stable asset identifiers. Photo viewer size changes preserve the current item and relative zoom/pan position, clearing obsolete page/return drag distances outside active restoration/opening transitions.

Thumbnail resizing keeps the displayed image instead of replacing it with a lower-quality preview. Initial loads request immediately; subsequent replacement requests for an already-visible image are debounced by 120 ms to coalesce intermediate rotation sizes. Cancellation invalidates scheduled and in-flight work, and smaller degraded callbacks cannot replace the displayed sharper image. Native full-screen video playback remains on the same player/controller across rotation.

Validation: source syntax comparison and whitespace checks pass with the existing parser limitations unchanged. Xcode/iOS tools are unavailable here. Device checks remain necessary: repeat portrait → landscape → portrait on Swipe, album/Kept/Removed grids, individual photos (including zoom), and playing/paused/iCloud-loading video; confirm no blank card or image-quality flash, unchanged current item/playhead/selection, readable hints in all languages and large text, proper grid reflow, and Reduce Motion behavior.

### From Photos collection management

Collection → From Photos does not offer collection-level Add Photos, Rename, or Delete Album actions. This applies to both the horizontal carousel and the full category list, including accessibility actions. User Albums retain those management actions. The management controller also rejects collection options for non-user-album collections.

Photos inside From Photos retain normal individual and selected-item actions: share, add to another album, and delete from Apple Photos with confirmation/favorite protection. Drag selection, favorite toggling, Info/location editing, and Live Photo/video playback also remain available. Removing an item from a source album is offered only for editable user albums; it is not offered for Photos-managed collections. There is no read-only restriction on the photos themselves.

Validation: source checks confirm both From Photos entry points open normal photo grids, both collection management entry points remain restricted to user Albums, and selected-item/single-photo actions use the existing shared controls. Whitespace and syntax comparison pass with existing parser limitations unchanged. Xcode is unavailable here. Device checks: long-press From Photos cards/list rows (no management menu); open them and select one/multiple photos to share/add/delete, test favorite protection and cancel; confirm user Albums still offer Add Photos, Rename and Delete Album.


### Similar Shots preparation and performance

Similar Shots replaces the manual full-original SHA-256 scan. One local 224-pixel preview is requested at a time; coarse hash bands and a short recent-candidate window narrow comparisons to at most eight candidates before Vision revision 2 verifies visual proximity. Groups are suggestions for manual review, not proof of identical originals, and comparison is conservative rather than exhaustive. Different screenshot/photo classes and substantially different aspect ratios are not paired. A bounded 2,048-record feature cache and 128 live-observation cache avoid unbounded inference memory. Group membership is merged without duplicate photo IDs.

The worker actor performs Photos enumeration, image decoding, Vision, and cache reads/writes away from the main actor. It waits 20 ms between items, including unavailable ones, prefers background Vision processing, and publishes new groups in batches. No original-file hashing or iCloud downloads occur. Saved group IDs/modification times are stored separately from bounded feature data, so cached groups can be resolved without loading feature archives. Reads validate current access, hidden state and modification times. Deletions are filtered from current results, including when the page is closed; permission changes clear cached analysis. Photos changes invalidate results for revalidation. Work pauses on backgrounding, Low Power Mode, and serious/critical thermal states; environment changes schedule a later retry. Analysis is not an iOS background-execution entitlement and does not continue indefinitely after the app is closed.

The page shows already-prepared groups without a Scan button. First-use preparation has a short honest empty state; no matches can be shown before they have been found. Group updates are deferred while selecting, sharing, or viewing a photo, preserving selection and viewer state. Existing drag selection, sharing, album actions, favorite protection, and explicit deletion confirmations remain. Labels and empty states have English, Myanmar, Japanese, and Simplified Chinese translations.

Validation: Foundation policy tests cover fingerprint candidate limits, screenshot/aspect filters, hash-band separation, merging overlapping saved groups, and ensuring a photo appears in only one group. Public iOS 17 Vision headers confirm revision 2, background-processing preference and secure-codable observations. Structural checks verify the page has no scan/start action and inference starts only through the delayed root task. Syntax/whitespace/catalog checks run here; Swift/Xcode are unavailable, so unit execution, compilation, similarity quality and performance still need a Mac/device. Device checks: first setup while continuing to swipe, opening cached groups after relaunch, nearby shots/true copies/unrelated images/Live Photos/edited photos/cloud-only previews, very large libraries, selection during updates, photo deletions/edits, limited/revoked access, background/foreground and Low Power/thermal pauses. Tune similarity thresholds with a representative real-device photo set before claiming exhaustive or exact matches.


### Favorite-toggle display continuity

Favorite/unfavorite writes keep their existing heart feedback and update the confirmed favorite state. Same-context Photos queue refreshes now retain the mounted cards while replacement pages are fetched. If a reviewed prefix spans several pages, the replacement queue is staged in bounded worker reads before a single publication; changing mode/date scope/permission still clears the inappropriate old queue. Deletions occurring during staging are excluded from the replacement.

Thumbnail reloads distinguish asset identity from the modification-date content key: the same photo retains its visible frame until a replacement arrives, while switching to a different asset still resets to that asset's cache. Pixel-level cache invalidation for real photo edits is preserved. Image updates explicitly disable inherited animation on the image itself; favorite markers and HeartCelebration retain their animation.

Validation: whitespace and syntax comparison checks pass with unchanged parser limitations; source review covers add/remove Favorite, invalidation vs asset identity, queue context changes and deletion during staging. A physical iPhone still needs to verify the reported flash is gone: toggle favorite repeatedly in All Photos, Photos, Videos, Date Rewind and Week Rewind; include Live Photos, cold cache/iCloud media, deep reviewed prefixes, rotation, external image edits and favorite undo. Confirm the card never temporarily becomes a spinner, the same asset stays visible, heart feedback remains, and the next card never displays the previous photo. This Linux environment cannot run an iOS build.


### Collection: Library and Utilities

Collection now separates everyday browsing from utility collections. **Library** contains All Photos, Favorites, Kept and Recently Removed. **Utilities** contains Similar Shots, Receipts, Documents, Handwriting, QR Codes, Recently Viewed, Recently Shared and Camera Photos. Albums and From Photos retain their existing carousel/navigation and management rules. Empty swipe queues point to the new Library section. Titles and new explanatory text have English, Myanmar, Japanese and Simplified Chinese translations.

Receipts, Documents, Handwriting and QR Codes are app-owned suggestions, not Apple's private Photos classifications. On-device Vision examines local previews, and OCR is used transiently for document/receipt evidence. Only category labels, asset identifiers, timestamps and manual corrections are stored; recognized text and QR payloads are not retained or opened. Detection is conservative and may miss items (including handwriting and languages unsupported by the device OCR). Users can add missed items and remove incorrect matches without modifying their originals. A receipt may also appear in Documents.

Preparation starts after the existing initial idle delay, shares one expensive-analysis gate with Similar Shots, caches modification dates, and pauses on inactivity, Low Power Mode or thermal pressure. Local-only thumbnails avoid automatic full-original/iCloud downloads. Saved matches appear on later visits; a first installation needs background preparation, and cannot show discoveries before analysis. Result grids resolve Photos assets in pages of 64 against current permission and hidden state. New/edit/permission changes invalidate preparation. Selection freezes incoming result reordering until the interaction ends.

Recently Viewed tracks full photo/card views **inside Keepora**, not Apple's viewing history or grid prewarming. Recently Shared records the system share sheet's successful completion, not opening/cancelling it or guaranteed delivery by the destination. Each history stores at most 200 unique asset IDs, supports removing entries and clearing history, and persists locally. Camera Photos automatically reads locally available camera make/model metadata; ownership cannot be inferred from it. Received camera photos can appear too. No manual marking is required. All manual Add Photos pickers exclude this app's Recently Removed items.

Every utility opens the existing shared media grid/viewer controls: drag selection, favorite state, Share, Add to Album and confirmed Delete; selection actions appear only when items are selected. Live Photo holding and video playback use existing media views. Removing a category/history match is a separate app-only action. Apple Photos Hidden and Recently Deleted remain managed by Apple Photos.

Validation in this change: whitespace, lexical Swift delimiter/string checks (not compilation), collection route/source checks, and four-language catalog/placeholder checks. Added Foundation policy tests for receipt evidence, QR evidence, document/handwriting separation, multilingual receipt markers, history limits/order and ownership/history inference boundaries. Swift/Xcode are unavailable in this workspace, so these tests and the iOS build have **not run**. Required Mac validation: `swift test`, Xcode build, then physical-device tests for incremental matches/cache relaunch, corrections, cancelled/completed shares, history clearing, ownership marking, denied/limited permission changes, staged/deleted/hidden items, selection while new results arrive, Live Photos/videos, rotation, large text, VoiceOver and all four languages. Confirm no concurrent expensive analysis, launch/scroll/swipe regressions, or hidden originals in results. Project signing/build metadata was not modified.


### Utilities carousel and section order

Collection shows Albums, From Photos, Utilities, then Library. Utilities uses a horizontal, view-aligned carousel of lightweight icon cards; tapping the Utilities heading opens the full vertically scrolling list. Both entry points use the same destination component, so Similar Shots and all seven new utilities retain identical galleries/actions. No photo requests or analysis starts are added for displaying utility tiles. Card widths scale with Dynamic Type, titles wrap, and the new VoiceOver heading hint is translated in all four languages. Existing native navigation, glass controls and Library links remain in place.

Validation: whitespace and lexical Swift checks, shared-route/section-order source checks and translation checks. This workspace has no Xcode/Swift, so an iOS build and device checks remain required for horizontal scrolling vs page scrolling, header → list → utility navigation/back behavior, all languages, large text, VoiceOver and portrait/landscape layouts.


### Swipe an album

Open Swipe's current-source button, then **Choose Album**. The searchable chooser lists user/shared albums and accessible From Photos smart albums, including Favorites. Protected Hidden and Apple Photos Recently Deleted are not public review sources. Selecting an album closes the chooser, shows its name in the source button, and queries only that album on the existing background pager (128 records per read). No whole-library asset enumeration or album-content preloading is added to the chooser. Returning to a media type or rewind mode clears the album source; choosing an album uses all supported photos/videos in it, including Live Photos.

Each album keeps its own persisted reviewed IDs; it can revisit photos already kept in All Photos or another album. Items staged in this app's Recently Removed are excluded. Left/right/album-save decisions still update the existing Kept/Recently Removed records; simply swiping never removes the original from its source album. Favorite, Share, Info, Live holding, video, undo and repeat-album destinations use their existing paths. Undo restores the action's album mark, and a current-membership guard prevents items restored from global collections from leaking into another album's queue. Source selection is session-only; album progress survives relaunch. Actual deletion removes corresponding album history marks.

Library-change refreshes re-fetch the album, including renamed titles and membership/favorite changes. A deleted/inaccessible source produces an unavailable state and never falls back to the full library. Empty/completed sources offer another album or Check Again; new unreviewed members become eligible on refresh. Album identity participates in visible-queue preservation to prevent carrying cards between sources. All new explanatory/empty-state strings have four-language translations and long source names truncate visually while retaining their full accessibility label.

Validation: whitespace, lexical string/delimiter checks, source-route/paging/history checks and four-language catalog checks. Foundation tests added for per-album independence, new members, staged removals, unknown membership and restoring progress. `swift test`/Xcode cannot run here (Swift and iOS SDK unavailable). Before release, build on a Mac and test real user/shared/smart albums, large/sparse libraries, full/limited/denied access, edits/renames/deleted albums, new/removed members, favorites changing a smart album, multi-album photos, switching sources during loads, undo/return/delete, media actions, relaunch progress, Live/video, all languages, Dynamic Type, VoiceOver and rotation.


### Completed album reviews and explicit queue return

Reopening an album does not reset its saved review marks: a completed album continues to show Album complete, while newly added unreviewed members become cards. Switching to All Photos also leaves that progress intact. The completed state now explains how to deliberately review the items again through Library's existing Return to Swipe Queue actions (including Select All and Return All).

Single-photo and bulk queue return now clear the returned asset IDs from **every** album's saved marks, independent of the current source. Returning selected photos does not reset other photos, albums or rewind history beyond the existing dated-return behavior. The shared save path persists the updated album history. Album membership and Recently Removed checks still apply; no Photos album membership or original is changed by returning to review. This also fixes returning photos while All Photos is selected, which previously left album marks intact.

Validation: whitespace/lexical and four-language catalog checks, plus policy tests added for completed-album stability, new members, explicit batch return, cross-album reset, untouched photos and empty returns. Swift/Xcode are unavailable here; tests and the app still require a Mac build and physical-device verification for finish → switch away/back → relaunch, new imports, selected/Return All actions and saved progress after relaunch.


### Swipe utility collections

Swipe → Choose Album now also lists Utilities: Similar Shots, Receipts, Documents, Handwriting, QR Codes, Recently Viewed, Recently Shared and Camera Photos. Search matches their localized titles. Choosing one closes the source chooser and uses the existing cards/actions. Utilities are review sources, not writable Photos albums or Add to Album destinations.

These sources use cached result IDs and resolve at most 128 Photos assets per worker read. Similar Shots cards are deduplicated across groups, preserving the cached order. An empty utility produces an empty queue, never a full-library fallback. Permission/hidden checks apply to every resolved page; Recently Removed stays excluded. A namespaced source key gives each utility independent persisted completion marks, with the same undo and cross-source Return to Swipe Queue reset behavior as albums. Selecting All Photos or another source retains existing marks.

Background discoveries and manual category changes reuse the existing idle/debounced refresh, and active-result set comparisons avoid refreshing just because view-history timestamps reorder. Initial cache restore does not trigger a fresh scan on opening the picker. Empty utility states explain how matches, Keepora activity or automatically detected Camera Photos become available. First-time matching still requires background preparation; existing saved results can be used immediately.

Validation: whitespace/lexical Swift checks, localized source labels, source switching/history/empty-ID paging checks. Added Foundation tests for unique utility keys, independent progress, global-return clearing and duplicate-free stable card IDs. Swift/Xcode are unavailable here: `swift test`, an iOS build and device checks remain required. Test all eight sources, incremental results during/after swipes, completed sources, global return/undo, no-result sources, selected-only/hidden/deleted items, search, Live Photos/video, relaunch, long translated names, VoiceOver and rotation. Signing/build metadata is unchanged.


### Visible Return All actions on every collection

A compact glass **Return All** pill now sits above the grid in every user album, From Photos album, Favorites, All Photos, Similar Shots and other utility collection. The completed Swipe album/utility state also has the button directly. Kept and Recently Removed both expose their existing Return All route. These actions remain separate from Share/Add to Album/Delete, which still require selection.

When the queue-return confirmation setting is enabled, the collection action confirms the collection name before doing work; when disabled, it starts immediately. It resolves the entire collection on a worker in batches of 128, rather than using only loaded gallery pages, checks Photos access and hidden state, and does not fetch images or start analysis. Utility scopes use their cached membership, and an empty utility never falls back to the whole library. A missing/deleted album fails without changing decisions. All Photos targets the accessible library, including staged photos.

The operation clears only the accessible member IDs from Kept/Recently Removed decisions, review timestamps, album/utility marks and dated review marks. Staged members return too; unrelated photo progress remains intact. Originals, favorites and Photos album membership do not change. History reset computation runs off the main actor; the app prevents competing gestures while the operation runs, persists the resulting state through the existing save path and refreshes the queue. The gallery shows a returned-item count. Return All follows the same confirmation setting as individual returns.

Validation: whitespace, lexical Swift, four-language placeholders and source-route/paging checks. Foundation tests added for scoped resets across album/utility/date histories, unrelated IDs, empty scopes and more than one page. Swift/Xcode are unavailable here, so tests/build still require a Mac. Device validation: each album/utility/gallery and completed Swipe action, cancel/error/limited permission, albums larger than 128 photos, hidden/inaccessible items, staged photos, empty sources, renamed/deleted albums, concurrent input blocking, reset persistence after relaunch, and original/favorite/album preservation.


### Compact Return All design

Every collection now uses the same short Return All label, curved return icon and native glass capsule (material fallback on older systems), with a 44-point minimum touch target. Gallery actions sit on the trailing edge; long translations can wrap without truncating the action, and VoiceOver retains the full “Return All to Swipe Queue” name and a review hint. Progress feedback and returned-item counts remain. Settings help now describes the shared behavior and no longer claims Return All always asks.

Validation: whitespace/lexical checks, all three new entries in four languages, preference wiring in collection/Kept/Recently Removed paths, confirm/cancel paths and unchanged data-reset code. No Swift/Xcode is installed here. Device checks remain: the default/on prompt, setting off immediate return in every route, cancel preserving progress, Don’t show next time + confirm vs cancel, setting on again after relaunch, compact glass appearance on supported iOS, all languages, Dynamic Type, VoiceOver and both orientations.


### Months and grouped Swipe sources

Collection order is now **Albums → From Photos → Months → Utilities → Library**. Months shows automatic capture-month collections, newest first, only for occupied months with accessible photos/videos. The month title includes its year in the selected language. The overview scrolls horizontally; tap Months to open a searchable vertical list grouped by year, then open a month to browse its media. These are app-owned date groups, not real albums created in Apple Photos. Undated and protected Hidden media do not produce month entries. Month groups use local-time Gregorian boundaries, including leap years and DST.

The month index is lazy: it starts when Collection is active or the month list opens, with one indexed `fetchLimit = 1` query for each occupied month. It jumps to before that month's start for the next query, skipping empty gaps without scanning every asset or decoding photos. Initial results publish progressively; the shared index is cached for the current library/permission/timezone revision. Covers use the existing thumbnail loader only when visible. Permission changes clear the cached index. New/date-edited/deleted media revalidate the groups; a month gallery defers reloading while selecting, busy or viewing a preview.

Swipe mode order remains **Browse → Revisit → Albums**. Inside Albums are four cards, using the Browse/Revisit design: Albums, From Photos, Utilities, Months. Each card opens only its own category's list, with searchable localized titles and an active-source marker. Choosing a month starts the normal paged swipe queue scoped to that year/month, with its own stable saved progress. New matching media can appear after completion. Return All follows the confirmation preference and resets only that month's currently accessible media; Favorites, originals and real album memberships stay unchanged. The same paged gallery, selection/share/album/delete/Live/video controls and compact Return All action are reused.

Validation: whitespace, lexical Swift and four-language catalog checks, section/category order and shared date-predicate wiring checks. Foundation tests added for leap months, year boundaries, invalid month values, timezone membership, DST duration, progress independence and category order. `swift test` and an iOS build cannot run here (Swift/Xcode unavailable). Mac/device checks remain: empty/sparse/large libraries, oldest/newest months, videos/Live Photos, limited/denied/revoked access, timezone changes, background/resume, new imports/date edits/deletions, carousel/list/source navigation, source progress/relaunch/reset and confirmation on/off, all four languages, large text, VoiceOver and rotation. Project signing/build metadata was not modified.


### Unified bottom-sheet Return All confirmation

Collection Return All now uses the same `QueueReturnConfirmation` bottom sheet as Kept/Recently Removed, replacing the system action dialog. With Settings → Confirmations → Return to Swipe Queue enabled, a read-only worker prepares the complete collection's accessible ID snapshot, then shows its name/count, explanation, Don’t show next time, a mint capsule **Return All to Queue** button, and Cancel. No review records change during preparation or on cancellation/dismissal. Confirming with Don’t show next time updates the existing preference; cancelling after toggling does not. With the preference disabled, Return All still acts directly.

Confirmed work starts only after sheet dismissal. Current membership/permission is revalidated and intersected with the snapshot, so photos added after the prompt or removed from the collection cannot silently enter the confirmed operation. The caller remains stable while the prompt is open; sheet controls explicitly remain enabled while the originating grid is busy. The completed Swipe source uses the same sheet and holds idle refresh/competing input until dismissal. Sheet height expands for accessibility text/landscape, and the translucent rounded sheet and full-width capsule match the reference design.

Validation: whitespace/lexical checks, shared-sheet routing, read-only preflight, confirm-after-dismiss vs cancellation paths, settings wiring and four-language primary-action copy. Foundation tests added for confirmed snapshot intersection, newly added/removed members, empty snapshots and setting-off snapshot-free membership. No Swift/Xcode is installed here: these tests and the visual flow still require a Mac/iPhone/simulator run. Verify all album, month, utility, All Photos, Kept/Recently Removed and completed Swipe entry points; prompt on/off; confirm/cancel/drag dismiss; Don’t show next time persistence/re-enable; permission/membership changes while open; large collections; Dynamic Type, VoiceOver, translations and rotation.


### Optional daily Revisit reminders

Settings → Reminders supports a Daily Reminder (off by default), a local time (7 PM initially), and optional Week Rewind on a chosen weekday (Sunday initially). The weekly reminder **replaces** that day's Date Rewind reminder. There is never an additional weekly alert. Notifications are silent, have no badge or photo details, use ordinary system priority, and are suppressed while the app is in the foreground. Permission is requested only when the user enables Daily Reminder. Denial leaves a clear Settings link; users can turn reminders off at any time.

The main rule is a single check-in reminder only on a day the user has not already opened Keepora. Foregrounding records a device-local visit timestamp, cancels that day's pending reminder and clears delivered Keepora reminder notifications. Future reminders remain. Midnight/significant clock changes while active count as that day's visit too. Next Reminder shows the actual next planned date/time, so enabling notifications during a visit does not imply another alert later that same day. Date Rewind or Week Rewind taps route directly to the matching Swipe mode; the route is retained through cold launch/Photos access loading, and waits for active edits, sharing or Return All confirmation to finish.

Scheduling uses UserNotifications locally, with no push server, network call, Photos query, image analysis, background execution entitlement, advertising identifier or remote engagement tracking. A rolling maximum of 60 one-shot daily requests is refreshed on app visits, preference/language/timezone changes and permission refreshes. If the app is ignored for the entire window, reminders stop rather than continuing indefinitely. System Focus, summaries and notification settings control actual delivery. A serialized scheduler prevents rapid preference changes/cancellation from leaving duplicate or stale requests. Only identifiers owned by this feature are removed. Notification content is generic rather than claiming unread photos exist.

Validation: whitespace, lexical checks, four-language strings and source wiring. Foundation tests added for visit suppression, next future fire times, one alert/day, weekly replacement, year rollover, the 60-request cap, invalid preferences, spring DST and repeated-hour autumn DST. Swift/Xcode are unavailable here, so tests and the iOS build have not run. Device/simulator checks: permission grant/denial/settings changes; first-day suppression and next-day missed-visit delivery; foreground silence; weekly replacement; changing time/day/language; rapid on/off; Focus/summary behavior; midnight/timezone changes; warm/cold notification taps into the correct mode with Photos denied/limited/loading; modal/edit/share handling; and disabling only this feature's requests. For delivery tests, use a previous-day visit fixture and background the app before the scheduled future date. Signing/build metadata and custom app-lock features are unchanged.


### Utility collections showing empty: preparation fixes

The initial empty-collection fix started preparation when a utility opened. The background-only refinement below supersedes that trigger and its numeric progress display. The UI retains explicit Low Power Mode/thermal pauses and an unavailable-photo note. Similar Shots restores the normal navigation bar. Existing saved results remain visible while preparation continues; there is no manual Scan button.

The shared preview request no longer discards every degraded callback while waiting indefinitely for a final high-quality image. It requests a fast local preview, accepts a usable returned image, resolves cloud/error/cancel terminal callbacks, and has a two-second deadline. A lock-protected completion guard resumes its continuation once and cancels both the deadline and Photos request safely, including callback-before-request-ID races. An unavailable preview therefore cannot hold the shared analysis gate forever. Errors affect one photo rather than aborting the entire worker. No automatic full-original or iCloud download is added.

Utility Vision requests are performed independently so an unavailable classifier does not suppress barcode/text detectors. Failed/partial/small-preview analyses remain retryable. A new optional automatic-analysis version makes old cached negative results eligible for a fresh check without deleting user additions, exclusions, ownership marks or activity history. Unavailable previews may be retried by lifecycle/background preparation after a 30-second cooldown; completed fully available scans do not restart on every tap. Progress is throttled and monotonic, with a final worker snapshot read before marking preparation finished. Empty-label metadata is saved without repeatedly rebuilding/sorting unchanged result lists.

Versioned per-category updates prevent a late background scan or cache restore from erasing newer Recently Viewed/Shared activity or manual corrections. Activity updates remain bounded to their own history list rather than rebuilding the whole classification index. Recent histories still track only Keepora actions, and Camera Photos uses camera metadata rather than guessed ownership.

Validation: whitespace, lexical Swift and four-language placeholder checks; source audits for terminal callback/deadline/cancellation paths, per-photo failure isolation, on-open and Swipe preparation, cache-version compatibility and progress publication. Foundation tests added for on-open starts, duplicate-worker prevention, retry cooldowns, finished scans, newer activity versus older scan snapshots and manual/history correction ordering. No Swift/Xcode is installed here, so these tests and iOS runtime behavior remain unverified. Device/simulator checks: identical local-photo copies in Similar Shots, known QR/receipt/document/handwriting samples, a cloud-only photo before local samples, cancelled/degraded/error/no-final preview callbacks, damaged assets, relaunch cache restoration/migration, low-power/thermal pause/resume, manual add/remove, viewed/completed-share history during scans, permission changes, new local previews after cloud downloads and large-library scrolling/swiping.


### Quiet utility preparation and native background continuation

Similar Shots, Receipts, Documents, Handwriting and QR Codes now share one background coordinator. Opening a utility gallery or choosing it for Swipe restores saved results without starting a scan. Foreground preparation starts after the initial eight-second settling period; no Scan button or blocking progress screen is introduced. Utility galleries show a checked-photo count once PhotoKit provides the library size. Similar Shots keeps the compact “Updating quietly…” indicator. Recently Viewed/Shared remain immediate Keepora-only activity histories, and Camera Photos automatically uses camera metadata without claiming ownership.

Expensive image work stays on utility-priority worker actors behind one shared analysis gate. Gallery scrolling and Swipe drags defer the next analysis request. Existing bounded preview deadlines, per-photo failure isolation, cached classifications and snapshot version ordering remain in place. Library edits queue a follow-up pass rather than cancelling every current pass. First-use results still require analysis, and cloud-only/unavailable images are skipped and eligible for a later retry; the scanner does not download the full library.

Leaving the app obtains a short UIKit background grant and schedules a native BGProcessingTask for later continuation. The delegate registers the task before launch completes. Debug and Release merge BackgroundInfo.plist with generated Info.plist metadata; its permitted identifier expands the app's actual bundle identifier. No signing team, version, build number or bundle identifier is changed. BGProcessing requests require neither network nor external power. Background launches do not count as a daily app visit for reminder suppression.

Expiration drains cancelled workers and persists results before ending the grant. Similar Shots stores an atomic continuation cursor, bounded feature cache and partial groups in protected, backup-excluded Application Support storage; existing cache files migrate automatically. Resuming begins after the last handled asset, with a date fallback for deleted anchors and a follow-up pass for newly added photos. Utilities reuse persisted per-photo versioned classifications instead of repeating completed recognition. Low Power Mode and thermal limits still pause work. iOS controls when and for how long background execution runs; suspension, force quitting, denied Photos access or unavailable cloud previews prevent any guarantee of uninterrupted completion. Results resume on later granted time or app use.

Validation in this Linux workspace: whitespace and lexical Swift checks, JSON/plist parsing, source wiring and lifecycle/cancellation audits. Swift/Xcode are unavailable, so no Swift tests, iOS build, device responsiveness or native background scheduling have been verified here. On a physical device, test first scan and cached opening; swipe/scroll during recognition; leave/return during scans; background expiration and scheduled task launch; relaunch after interruption; deleted cursor anchors and new imports; cloud-only previews; denied/limited/revoked access; Low Power Mode/thermal transitions; and reminders after background-only launches. In Xcode verify the archived Info.plist contains the expanded task identifier and processing background mode, then run the Foundation policy tests and Archive before release.


### Automatic Camera Photos

Camera Photos replaces the manually marked ownership category in Utilities and the Swipe album chooser. It reads TIFF camera make/model fields from locally available original image metadata through PhotoKit and ImageIO, without full-resolution pixel decoding or network downloads. Screenshots and empty/placeholder metadata are excluded. A camera photo received from someone else qualifies; a photo with stripped metadata may not. The gallery explains this distinction, has no manual Add Photos button, and keeps selection, sharing, Add to Album, confirmed deletion, Return All and category exclusions.

Detection runs inside the existing shared background preparation gate, with a bounded request deadline and cancellation. The optional per-asset camera flag is independent of Vision's existing analysis version: old cached text/QR classifications remain reusable, and a failed preview does not suppress a successful camera-metadata match. Unavailable original metadata stays retryable; known missing metadata is cached as a negative result. Metadata is rechecked when the asset changes. Only the classification flag is retained, never the camera strings. Legacy capturedByMe manual marks are retired rather than treated as evidence of camera capture; other utility history/corrections remain intact. English, Myanmar, Japanese and Simplified Chinese labels/help are updated.

Validation: whitespace/lexical Swift checks, localization JSON and source wiring audit. Foundation regression cases cover camera metadata from multiple manufacturers, absent/blank/placeholder fields, screenshot exclusion, the distinct new category key and rejection of image-classifier labels as evidence of camera capture. Swift/Xcode are unavailable here, so these tests and the iOS app have not been built or executed. Physical-device checks remain: local iPhone/other-camera HEIC/JPEG/RAW and edited photos, received photos, screenshots, stripped metadata, iCloud-only originals, timeout/cancellation/background resume, cache migration, library edits, shared gallery actions and Swipe queue completion/Return All.


### Horizontal viewing in every collection

User albums, From Photos smart albums, Months, All Photos/Favorites and every utility now open the shared full-screen album viewer. Similar Shots follows the displayed group order. Swipe left/right to view neighbouring items, with edge resistance, interruptible spring transitions, reduced-motion support, pinch inspection, rotation resizing and VoiceOver next/previous/close actions. Only the current photo and its immediate neighbours request large previews; only the current photo plays Live Photos. Double-tap/favorite, information, full-screen video, sharing and album/deletion actions target the current item.

The sequence stays stable while background discoveries or view-history events update. Album and utility sources load additional 64-item batches as the viewer approaches the loaded end, even while their grid is covered; the position label adds a plus sign while more items remain. Deleting/removing the current item advances to the next available neighbour, uses the previous one at the end, or loads the next batch before closing an empty source. Album membership changes are reconciled against the original source. External deletion is deferred during an active share/edit/info/video flow, and permission changes close the viewer. Existing source-album management restrictions and original-deletion confirmations are preserved.

Validation: whitespace/lexical Swift checks, existing localization-key coverage and source wiring for all three gallery entry points, batch continuation, current-item actions, nearby preview bounds, removal and permission handling. Swift/Xcode are unavailable here; no iOS build or gesture/runtime test has run. Before release test first/middle/last photos, one-item/empty albums, rapid swipes, 64/65/129-item sources and missing utility IDs, background scan discoveries, favorite/unfavorite, all share/album/delete flows, permission loss, video/Live Photos, pinch, portrait/landscape, large text, VoiceOver and Reduce Motion on a physical iPhone.


### One viewer for Kept, Recently Removed and every album

Albums, From Photos, Months, Library and Utilities now render the existing CollectionDetail used by Kept/Recently Removed. AlbumPhotoPreview is only a presentation adapter: it has no separate drag thresholds, panel movement, cancellation spring or exit animation. The original photo viewport, background fade, pinch handling, horizontal paging, short-drag spring-back and thumbnail-return animation are shared. The separate panel-slide implementation and its unused dismissal policy/tests have been removed.

Each source grid records its real thumbnail frames and visible viewport, then keeps the current photo's cell laid out while paging. Native cover entry/exit animations are disabled for album previews so they do not compete with CollectionDetail's opening/return animation. The source grid remains beneath a transparent host. Album sources retain current-item favorite, sharing, membership management, confirmed original deletion/removal and incremental loading; the Kept/Recently Removed action sets remain source-specific. Background discoveries do not replace an open album's viewing sequence, and album actions block gestures while active.

Single taps on the Swipe photo leave the deck in place. The full-screen photo viewer and thumbnail return are available from Collection. Double-tap still toggles Favorite. The play button opens the video player directly. Kept and Recently Removed preserve the starting grid position even when the tapped cell is partly visible.

Similar Shots presents directly in the Kept and Recently Removed window overlay. The grid retains its scroll position and ignores scan status and group updates while viewing. Debug builds log tap, zoom start and finish, return or fallback fade, and close timestamps without asset identifiers. Compare the first four taps after launch with subsequent taps in the Xcode console. These timings measure transition phases, not frame rates.

Device checks for the shared viewer include opening and closing partially visible cells, slow drags and reversals, quick flicks, rapid paging followed by dismissal, offscreen and paginated items, pinch, rotation, Reduce Motion, video, sharing and deleting the last item.

PhotoKit change notifications refresh every Swipe source, including All Photos. Keepora combines rapid notifications over 80 ms and waits for active gestures or writes to finish. Open grids keep their current thumbnails while replacement pages load. Selection and open previews defer grid replacement. Utility classifications still depend on background analysis.

Receipt and QR recognition version 3 rechecks older automatic results with oriented local previews up to 1600 pixels on the long side. Degraded previews can add matches but remain eligible for retry. The scan preserves manual inclusions and exclusions. Similar Shots continues to use 224-pixel fast previews. The checked count includes cached and unavailable photos.

### Smart Albums and search

Collection now orders Albums, From Photos, Months, Smart Albums, Utilities, then Library. Open Smart Albums to search or browse vertically. The horizontal cards use accessible local covers. Food, Pets, Nature, Vehicles, Buildings, People, Flowers and Beaches share utility galleries, manual corrections, review progress and Return All. People uses face presence and subject tags without identifying individuals. Categories may overlap and never create or modify Apple Photos albums.

The initial scan starts once the library snapshot is available. Camera metadata I/O can overlap with Vision, which remains serialized across scanners. Keepora batches visual requests on a local preview and runs accurate OCR only for candidate images. A separate version for Smart Albums permits a 384-pixel backfill for existing utility records without repeating completed OCR or QR detection. Similar Shots keeps its own thumbnail and feature cache. Foreground interactions yield priority, elevated temperature adds pacing, and Low Power Mode or serious thermal pressure pauses work. iOS controls background time. Local previews may be missing for cloud-only assets.

Vision supplies image labels. AlbumEvidence.mlmodel is a small multi-label logistic model trained on synthetic confidence pairs representing editorial rules. It accepts the two strongest label confidences per topic in PhotoUtility.smart order. It has no image encoder or real-photo accuracy benchmark. Regenerate with Python, NumPy and coremltools 9 using `python Tools/train_album_model.py`. Xcode compiles the model in the app target. If inference fails the scanner falls back to conservative Vision thresholds.

Search ranks indexed visual subjects and category names with optional English word neighbors from Natural Language. Partial matches are included. It cannot infer arbitrary relationships, count people or identify a person. Localized category names and selected Japanese and Chinese keywords are supported. Only category names, visual tags, limited receipt concepts, identifiers, dates, scan state, corrections and activity history are persisted. Raw recognized text, QR payloads, face coordinates and face embeddings are excluded from the search index.

Run `swift test` on macOS to exercise the model compilation and policy tests. Build the iOS target, then test a fresh library and a previous v3 utility cache, overlapping subjects, QR/receipt images, a manual correction, limited access, Low Power Mode and relaunch. Compare time to first match and full scan, memory, thermal pressure and swipe frame times on the same device and library.

### Progressive scanning and responsiveness

A normal shared pass requests an 896-pixel local preview. Smart-only backfills use 384 pixels. Opening QR Codes requests 1,600 pixels for upcoming unprocessed utility images. A text, screenshot or page candidate queues a separate 1,600-pixel accurate OCR check, which also retries missing QR detection. Tiny text and barcodes can escape preview detection. Existing completed records keep their versions. Pending text geometry is saved in the index and the queue is rebuilt from those flags after a restart. A previously completed library does not need a full recognition pass after this upgrade.

Accurate text checks are interleaved with previews. Opening Receipts, Handwriting or Documents advances queued text work. Smart Albums, QR Codes and Camera Photos favor preview coverage. Idle charging at nominal thermal state increases the share of text checks. Photo viewing slows both workers. Dragging defers new recognition work until the interaction settles. iOS still determines available background time. A running Vision request can finish before yielding.

Gallery and search requests use a separate actor from Vision. Batch results merge into affected lists, and loaded gallery items keep their relative order while new results arrive. Reopening restores normal capture or relevance order. Progress changes only update the status view. Recent activity writes a small protected history file. Older index-only history is read automatically on first use.

On a Mac, run `swift test` and build the iOS target. On a device compare time to first match, time to complete, frame hitches and energy for a fresh scan and a cached relaunch. Include a screenshot-heavy library, small QR codes, interrupted OCR, low power, limited Photos access and switching from a Smart Album to Receipts mid-scan. Check that manual corrections and recent history survive relaunch.

### Reducing total scan work

Similar Shots now stores a compact fingerprint per accessible photo, plus a digest of the ranked candidates it successfully compared. The 2,048-item window limits comparisons. It no longer limits how many fingerprints survive the next scan. The first pass after updating can reuse hashes from the previous cache but must fill any missing fingerprints. A pass still visits Photos metadata to detect changes.

Vision generates feature prints on demand for plausible pairs. Only a small rolling set of previews and feature prints stays in memory. Candidate changes, edits, failed checks and missing saved pairs require revalidation. The stored digest uses candidate identifiers and modification times, and never leaves the device. Unlike a fixed-size feature cache, the lightweight index grows with the photo count.

Preview loading and Vision can overlap across the two scanners. Vision stays serialized. The lower priority scanner waits briefly only under contention. Utilities also skip a second large QR check when the first already used that size.

For device validation, compare the Xcode debug lines “Utilities finished” and “Similar Shots finished” on first launch, unchanged relaunch, a single edit and an interrupted scan. They report aggregate work counts and elapsed time from launch. Check unavailable iCloud previews separately. A zero count for a stage means no new work in that stage, even if metadata validation is still running.

### Automatic and on-demand recognition

On battery, the normal automatic pass prepares Smart Albums, Camera Photos and Similar Shots. Opening Receipts or Documents in Collection or Swipe enables shared document detection and OCR. QR Codes enables barcode detection and Handwriting enables handwriting classification. Leaving the advanced album pauses its outstanding work on battery. Results, manual corrections and pending text checks are retained. Other advanced categories can remain incomplete until opened or charged, including their contributions to search.

Charging or running on external power with a full battery enables all checks. When only advanced work remains, Keepora requests a background processing opportunity on external power. iOS controls grant timing, and Low Power Mode, thermal limits, permissions and unavailable local previews still apply. No preference switches or new permissions are required.

The recognition cache stores per-photo completion flags separately from Smart Album progress. A legacy version 3 entry with no flags represents the former combined scanner. Pending text candidates are honored independently. Debug log flags are 0 for quick only, 1 for document and receipt recognition, 2 for QR codes, 4 for handwriting and 7 for all three checks.

Device checks should cover launch on battery, opening each advanced source in both tabs, changing albums during OCR, switching tabs, a full-screen preview, unplugging mid-scan, relaunch with pending text checks, and an iOS background grant. Confirm cached matches stay visible and a battery-only quick pass logs zero detailed checks.

### Overlapping photo reads

The utility scanner keeps up to three quick previews or two advanced previews in flight, including the current item. Similar Shots can prepare the next thumbnail hash while comparing the current one. Cached items skip the corresponding work. Both scanners consume results in library order and still share one Vision slot. Cancelling a pass cancels queued reads. Interrupted work resumes from committed results.

The checked count excludes queued text checks. A separate count shows how many candidates are currently waiting for text recognition. More candidates can appear as previews arrive.

In a debug build, filter the Xcode console for “Utilities” to compare wall time and average camera, thumbnail, Vision wait (gate), Vision execution and detailed text check times. Reports run every 250 previews and when a pass ends. Stage durations overlap and include some work on upcoming items. Compare the same library, power state and cache state on a physical device. Check a cold scan, an unchanged relaunch, and cancellation while changing albums.

### Resuming after a power change

Quick and advanced scans count different work. Keepora checks the saved local identifiers, modification dates and completed recognition flags against the current Photos library before showing a count. A completed photo needs no preview. A photo waiting only on text goes straight to the detailed queue. Edited or unavailable items can require another attempt. In-flight checks may be interrupted when power changes. The debug message “Utilities resumed” reports how many photos were reused and how many need previews or text checks.

For device validation, unplug during a charging scan, let the quick scan advance, then reconnect. Compare the advanced count with the previous advanced count. Repeat after editing one previously checked photo and after relaunch. Check small faces and distant subjects on the smaller quick preview. Document, receipt and QR preview sizes are unchanged.
