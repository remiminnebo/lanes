# Renders a two-voice dialogue into two clips of equal length. Each clip holds one voice's
# lines and silence while the other voice talks, so played together they take turns.
import os, subprocess, sys, tempfile, wave

LEAD_IN = 2.0   # seconds of silence first, so Lanes has set up its routes before anyone talks
GAP = 0.35
RATE = 22050

voices = {"laptop": "Good News", "speaker": "Cellos"}
lines = [
    ("laptop",  "Hello! I am the MacBook. Small, shiny, and extremely important."),
    ("speaker", "I am the Acton three. I have bass. So much bass."),
    ("laptop",  "Bass? I have a keyboard. And eleven thousand unread emails."),
    ("speaker", "Nobody dances to emails. Kneel before my volume knob."),
    ("laptop",  "Fine. You play the music. I will do the spreadsheets."),
    ("speaker", "Deal. Now everybody, wiggle."),
]

out_dir = sys.argv[1]
tmp = tempfile.mkdtemp()
frames = {who: bytearray() for who in voices}

def silence(seconds):
    return b"\x00\x00" * int(seconds * RATE)

for who in voices:
    frames[who] += silence(LEAD_IN)

for i, (who, text) in enumerate(lines):
    path = os.path.join(tmp, f"{i}.wav")
    subprocess.run(["say", "-v", voices[who], "--file-format=WAVE", f"--data-format=LEI16@{RATE}", "-o", path, text], check=True)
    with wave.open(path) as w:
        data = w.readframes(w.getnframes())
    for other in voices:
        frames[other] += data if other == who else b"\x00" * len(data)
        frames[other] += silence(GAP)

for who, data in frames.items():
    with wave.open(os.path.join(out_dir, f"{who}.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(bytes(data))
    print(who, f"{len(data) / 2 / RATE:.1f}s")
