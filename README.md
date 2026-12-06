# Choproom

A browser-based, MPC-style sampler for touchscreens and keyboards. It ships with Midnight Dust, a 16-sound kit synthesised on the device, and three empty banks for your own samples and chops.

## Run locally

From the repository root, run `python3 -m http.server 8000 --directory dist` and open `http://localhost:8000`. The app is buildless and has no package dependencies. For a phone, serve the same directory over HTTPS.

## Play a kit

- Tap a pad or use its printed keyboard shortcut. The bottom row starts with Z, X, C and V. One-shot plays the whole selection. Gate stops when you lift your finger or release the key.
- Select a pad and choose **Load sample**. Audio decoding uses the formats available in your browser. WAV PCM is a good starting point.
- In **Sample editor**, drag the trim handles or enter the start and end times in seconds. **Chop** creates 2, 4, 8 or 16 slices. Drag individual cut markers, audition the slices, then choose the destination bank and starting pad. The dialog identifies occupied destination pads before assignment.
- Each pad has its own effects chain. Add compression, low-pass or high-pass filtering, reverb, tape delay, distortion, bitcrushing or chorus. Click the effect name or dial to edit its parameter. The switch bypasses an effect; **Stop all** silences playback and effect tails.
- **Save kit** stores the kit on this device or downloads a portable `.chopkit` that includes imported audio. **Kit library** opens saved kits or imports a kit file. Samples are decoded locally.

The application targets web browsers. It does not contain an Akai MPC standalone package or a native iOS binary.
