# Emulator end-to-end test for the report-stopped test mode

`.github/workflows/e2e-emulator.yml` runs this on an Android 15 emulator (x86_64, Google APIs)
with Android Auto 17.7 installed as an updated system app, Open Headunit Test (the github flavor
of this branch, `stoppedtest` build type) in Self Mode, a Morphe-patched YouTube declared as a
parked app, and DriveSim, a mock GPS that drives the phone at 60 km/h.

Stage `youtube` runs three phases, each recorded:

1. Test mode off: Android Auto should take YouTube off the screen when the car moves.
2. Test mode on (turned on in Settings before connecting): YouTube should keep playing.
3. Next connection, with no change: the switch turned itself off, so it is blocked again.

Each phase writes `<phase>-marks.tsv` (a timeline of the steps), `<phase>-logcat.log`, and the
recordings `<phase>-a.webm` (Settings and connecting), `<phase>-b.webm` (Android Auto launcher,
YouTube) and `<phase>.webm` (the drive).
