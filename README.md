<p align="center"><img src="Assets/AppIcon.png" width="112" alt="BetterSnap icon"></p>
<h1 align="center">BetterSnap</h1>
<p align="center"><b>A Windows-style snipping tool for the Mac.</b><br>Take a screenshot, copy the text in it in 18 languages, mark it up, or record the screen.</p>
<p align="center"><a href="https://github.com/sombolian/BetterSnap/releases/latest"><img src="docs/images/download.svg" height="44" alt="Download BetterSnap for Mac"></a></p>
<p align="center"><sub>Free and open source · macOS 14 or later · Apple silicon</sub></p>

![Animation: the screen dims, a part of a web page is selected, its preview slides in, and the Hebrew and English text in it is selected and copied](docs/images/snip.gif)

Press **⌥⇧S**, drag, let go. The screenshot is on the clipboard, and a small preview waits in the corner: click it to edit, drag it into any app, or ignore it.

- **[Copy text](#copy-text-from-a-screenshot-in-18-languages)** from anything you can see, also in Hebrew and Arabic.
- **[Mark up](#mark-up-a-screenshot)** with arrows, text, highlighter and blur.
- **[Record](#record-the-screen-scroll-and-the-rest)** the screen, or scroll a whole page into one picture.

## Copy text from a screenshot, in 18 languages

Press **⌥⇧T** and drag over any text, or open a snip and click the text button. Everything BetterSnap found lights up, and you select it like on a web page. Copy all of it, only a part, or a table for a spreadsheet.

![A Hebrew page with English names in it. Every line of text is highlighted, and a sentence is selected](docs/images/hebrew.png)

- **No language to choose.** Hebrew, Arabic, Persian, Greek, Russian, Hindi, Bengali, Tamil, Thai, Turkish, Polish, German, French, Spanish, English, Chinese, Japanese and Korean. Two in one line are fine.
- **Right to left works.** Hebrew and Arabic come out in the order you would type them, with English words, prices and dates where they belong.
- **Everything stays on your Mac.** The text recognition is part of the app and of macOS. Nothing is uploaded, and it works without internet.
- **Links, QR codes and tables** are recognized too. **Quick redact** covers email addresses and phone numbers; look the result over before you share it.

<details>
<summary><b>How well does it read?</b></summary>
<br>

We drew 11,200 lines of text, 400 to 600 per language: 11 to 32 pixels high, in up to three common fonts, light and dark, many with English words, prices and dates in them. This many came out without a single mistake:

| Language | Perfect lines |
| --- | --- |
| Hebrew, Greek, Persian, Arabic | 99 to 100 % |
| Turkish, English, Hindi, Bengali, German, Russian | 97 to 99 % |
| French, Tamil, Spanish, Polish, Thai | 93 to 97 % |
| Korean, Japanese | 90 to 91 % |
| Chinese, simplified and traditional | 75 and 68 % |

Most of the other lines have one wrong character. These are clean drawn pictures, so expect a bit less from real screenshots.

**Where it still fails:** a single short line of Greek can come out as nonsense, and very large Greek, Arabic or Tamil headings lose letters. An icon beside a word is sometimes read as a letter. Handwriting wasn’t tested.
</details>

## Mark up a screenshot

Click the preview and the editor opens. Highlight a line, write next to it, point at it with an arrow, and blur what nobody should see.

![Animation: a line is highlighted, a note and an arrow are added, an email address is blurred, and the picture is copied](docs/images/mark.gif)

- **Tools.** Pen, highlighter, eraser, arrows and shapes, text, numbered steps, spotlight and crop.
- **Hide things.** Blur, pixels or solid black. For passwords and the like take black: nothing can be read back from it.
- **Change your mind.** Marks can be moved and changed as long as the editor is open, and there is undo and redo.
- **More in the menu.** Rotate, resize, adjust the colors, put it on a background, remove the background, or combine several pictures.

## Record the screen, scroll, and the rest

- **Four ways to snip.** Rectangle, window, full screen or freeform.
- **Record.** Press **⌥⇧R** and choose an area. Pause, stop, add your microphone or the Mac’s sound. You get an MP4.
- **Scrolling screenshot.** Drag over a page and it scrolls by itself into one tall picture.
- **Small helpers.** Repeat the last area, start after 3, 5 or 10 seconds, pick a color, measure in pixels, or pin a snip on top of everything.

<p align="center"><img src="docs/images/toolbar.png" width="560" alt="The snipping toolbar with rectangle, window, full screen, freeform, copy text and record"></p>

## Install

**With one line in Terminal.** It downloads the latest release, puts it in Applications and opens it. [The script](install.sh) is short, so you can read it first.

```sh
curl -fsSL https://raw.githubusercontent.com/sombolian/BetterSnap/main/install.sh | bash
```

**By hand.**

1. Download **BetterSnap.zip** from the [latest release](https://github.com/sombolian/BetterSnap/releases/latest), unzip it and drag **BetterSnap** to Applications.
2. Open it. macOS says **“BetterSnap” Not Opened**. Click **Done**.
3. Open **System Settings › Privacy & Security**, scroll down to the line about BetterSnap and click **Open Anyway**. Enter your password and open it. The button is there for about an hour after step 2.

The download is 47 MB. Most of that is the model that reads Hebrew, Greek and the others.

You only do this once per version. macOS asks because the app isn’t notarized: that takes a paid Apple developer account, so Apple hasn’t checked this download. If you’d rather not trust it, [build it yourself](#build-from-source). The Terminal line skips the question, because macOS only asks about files that came through a browser or a similar app.

## Permissions

| Permission | What for |
| --- | --- |
| Screen Recording | Screenshots and recordings |
| Accessibility, optional | Scrolling by itself. Without it you scroll and BetterSnap follows |
| Microphone, optional | Your voice in recordings, on macOS 15 or later |

After an update macOS wants them again, because BetterSnap has no paid Apple certificate. Click **Allow** in the app and it starts over by itself.

macOS also asks now and then whether BetterSnap may keep recording the screen. Click **Allow**, or snips stop working.

<details>
<summary><b>macOS 27.3 or later: where Accessibility went</b></summary>
<br>

macOS 27.3 calls this permission **System & App Protection Override**, and you add the app there yourself. **Allow** in BetterSnap opens the page and shows these steps:

1. Under **System Settings › Privacy & Security**, open **System & App Protection Override** and click **+**.
2. Choose BetterSnap. Not listed? Click **Choose App** and pick it in Applications.
3. Click **Override System Protections**. *Choose Apps* covers just a few.
4. Confirm the warnings every app gets, then enter your password.

Apps you allowed before updating keep their access. On macOS 27.0 to 27.2 the page is called *Device Control and Data Access*. BetterSnap was tested on macOS 27.2; the steps for 27.3 come from Apple and from other developers.
</details>

## Privacy

Text is read on your Mac, in every language. Your last 30 snips are kept on this Mac, and you can turn that off. Nothing is sent anywhere, with one exception that is off until you set it up: you can upload a snip to your own S3 or Cloudflare R2 storage. The keys stay in your Keychain.

## Questions

### Is there a Snipping Tool for Mac?

macOS has its own screenshot tool on ⇧⌘5. BetterSnap is for people who miss the one from Windows: one shortcut, the same shapes, copy text and markup in one place.

### How do I copy text from an image, a PDF or a video on my screen?

Press ⌥⇧T and drag over it. Whatever you can see, you can copy. For a picture file, open it first so that it’s on the screen.

### Is there an OCR app for the Mac that reads Hebrew?

Yes, this one. The text recognition in macOS 27.2 can’t read Hebrew, so BetterSnap brings its own model for it. The same goes for Greek, Persian, Bengali and Tamil. Arabic, Hindi, Thai, Turkish and small print go through it as well, because it makes fewer mistakes there.

### Why is the app so big?

The model takes 54 MB. It is loaded only for text that needs it and leaves memory right after. The first time after an update, macOS prepares it for a few seconds.

### Can I use other shortcuts?

Yes, all of them can be changed in the settings, and *Full screen* and *Repeat last area* can have one too.

<p align="center"><img src="docs/images/settings.png" width="620" alt="The settings of BetterSnap: shortcuts for a new snip, full screen, repeat last area, copy text and record the screen"></p>

### What about other screenshot apps?

[Shottr](https://shottr.cc) is a fast, mature choice for screenshots, text and scrolling. [macshot](https://github.com/sw33tLie/macshot) and [Snapzy](https://github.com/duongductrong/Snapzy) are open source, record video too and do more than BetterSnap. BetterSnap stays close to the Windows tool.

### Where is the app after I close the window?

It waits for its shortcuts. There is no menu bar icon. Open BetterSnap again to see your recent snips and the settings. Quitting it from the Dock or with ⌘Q only closes its windows, so the keys keep working. To quit it completely, use the power button in its window.

<p align="center"><img src="docs/images/window.png" width="620" alt="The BetterSnap window with recent snips"></p>

### How do I uninstall it?

Turn off *Open at login*, quit it with the power button in its window, and move it to the Trash. Your recent snips are in `~/Library/Application Support/com.sombolian.bettersnap`.

## Build from source

You need Xcode 26 or later. There are no packages to fetch.

```sh
git clone https://github.com/sombolian/BetterSnap.git
cd BetterSnap
./build.sh --install
```

`./build.sh` alone leaves the app in `build/`, and `./test.sh` runs the tests. The repository holds the model, so cloning takes about 50 MB.

Every new build needs its permissions again. `KEEP_PERMISSIONS=1 ./build.sh --install` keeps them, but then any program on your Mac that claims to be BetterSnap could use them too.

## More for the Mac

[BetterSwitch](https://github.com/sombolian/BetterSwitch) (Alt+Tab with window pictures) · [BetterPreview](https://github.com/sombolian/BetterPreview) (window previews on Apple’s Dock) · [BetterDock](https://github.com/sombolian/BetterDock) (a Dock with one icon per app, widgets, and a live card that shows your music, timers and what just happened) · [LidAwake](https://github.com/sombolian/lidawake-mac) (keep a closed MacBook awake)

## License

[MIT](LICENSE). The text recognition model is **PG-OCR Multilingual v1** by loay, under the [Apache License 2.0](LICENSE-PG-OCR). Only its file format was changed for BetterSnap.

Not related to BetterSnapTool, the window manager by folivora.AI. Mac, macOS and Finder are trademarks of Apple Inc. Windows is a trademark of Microsoft. BetterSnap is an independent app, not made or endorsed by either.
