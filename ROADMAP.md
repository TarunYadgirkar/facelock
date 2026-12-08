# Roadmap

What to do next, in order. The first three need a real camera and a real owner; nothing else should ship before them.

## 1. Measure the camera on hardware

The target is a median of 0.6 s or less of camera on-time per present check (1.2 s p95), against 2.04 s in the Python version. The engine stops at the first frame that shows you, but camera open, first frame and exposure settle have only been measured on the stored-image camera. Run Settings > Diagnostics > Measure Camera Timing, then check the weekly median in Settings > Privacy after a few days of use. Camera time is the battery lever: CPU energy is already a few joules an hour.

## 2. Tune the provisional limits from a week of the log

S = 0.25, the quality gate (eyes 28 px apart, 25° roll, 0.5 yaw, luma 40, 35% of the enrollment's sharpness) and the enrollment pose rules come from LFW stand-ins, not from a person at a webcam. Read `~/Library/Logs/FaceLock/checks.jsonl` after a week: how often owner checks come back unclear and why, how many countdowns you cancelled (the false-lock rate), and how close your scores sit to T.

## 3. Decide on the still-face check

It ships in Observe mode. Count its flags in the log while you work normally; switch the default to On only if you are never flagged.

## 4. A recognizer you can redistribute

The InsightFace r50 weights are for non-commercial research only, so the public DMG ships without them and each user downloads them from InsightFace on first run (2.0). A permissively licensed recognizer, baked off with `facelock-bench accuracy`, would remove that download and the licence question for anyone who wants to use FaceLock commercially.

## 5. Photo and screen replays (experimental)

- A planar-motion test: when the head moves, a print fits one homography and a face shows parallax between the nose and the face outline.
- MiniFASNet (Apache-2.0, 80x80 input) on Core ML behind an experiment flag, enabled only after measuring its catch rate and your false alarms on a spoof set recorded locally (prints, a phone, a laptop screen). That set is never committed.

Neither tells a video of you from you. The README must keep saying so.

## 6. Event hooks for Shortcuts

Run `~/Library/Application Scripts/com.tarunyadgirkar.facelock/event <name>` on `away`, `locked`, `back`, `someone_else` and `still_face`, so Shortcuts can change Focus or mute a chat app without FaceLock knowing about either.

## 7. Bluetooth as a second signal (design open)

A paired iPhone or Watch going out of range is the other cheap presence signal. A phone left on the desk is the hole, so the face stays the lock trigger; Bluetooth may only shorten the grace when the phone has gone too, never extend it.

## Known limits to document, not fix

Masks, large head turns and low resolution degrade ArcFace; a masked or turned-away owner reads as absent, and the rechecks and countdown are the mitigation. Siblings and twins can score like the owner. macOS offers no IR or depth camera to third-party apps, so an RGB webcam is the ceiling.

## 8. A check under 10 ms and 15 mJ on a busy Mac

The app's own code takes under 2 ms a check, but under memory pressure macOS pages its idle memory out between checks and each check faults Core ML's pages back in (11 to 14 ms of CPU and 31 to 38 mJ a check with swap nearly full, 7.2 ms and 19 mJ without paging). Measure on an idle Mac with `facelock-bench app` first; if paging still dominates, try keeping the models' working set resident between checks and compare footprint against the per-check saving.
