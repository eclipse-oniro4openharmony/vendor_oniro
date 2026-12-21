# Oniro distribution HAPs

This directory is the self-contained home of the **Oniro-customized** apps that
ship on top of the stock OpenHarmony HAP set — the Oniro app store, the
FlorisBoard IME, a rebuild of the platform **camera** carrying a rotation
fix, a rebuild of the platform **settings data** provider with Oniro
defaults (lock screen sounds off), a rebuild of the platform **Settings** with the Oniro
logo on its About card, a rebuild of **SceneBoard** (launcher, system UI, lock
screen) with Oniro fixes, and the **Super Bright Flashlight** app. They are **opt-in** and **all or nothing**: one gn arg,
`oniro_install_custom_haps`, takes the whole set or none of it. The default
product build installs none of them.

> The system shell (SystemUI / Launcher) is provided by **SceneBoard**
> (`window_manager_use_sceneboard`), so the app store and FlorisBoard only *add*
> bundles — nothing stock is swapped out for those. (The camera, settings
> data, Settings and SceneBoard are the exception and replace stock haps.) Earlier revisions carried
> Oniro-customized SystemUI / Launcher / Settings HAPs and reached into
> `applications/standard/hap` via a gn `oniro_ui_flavor` switch; both were dropped
> once the tree moved to SceneBoard.

```
oniro-haps/
  oniro-haps.json        SINGLE SOURCE OF TRUTH: descriptor + Bucket-4a provenance
  build-oniro-haps.sh    clones each app from its pinned remote (or copies an
                         in-tree one) and builds it
  branding/              generator of the Settings About card image + logo notice
  BUILD.gn               generates one prebuilt_etc per descriptor module
                         (read_file of oniro-haps.json) + group("oniro_custom_haps")
  haps/                  built HAPs + SHA256SUMS (gitignored — not committed)
```

The HAP set is defined **once**, in `oniro-haps.json`: both the driver script
and `BUILD.gn` read it, so adding/removing an app or module is a
descriptor-only change.

## How they reach the image

`BUILD.gn` here exposes `group("oniro_custom_haps")`, and the product component
lists it in its `bundle.json` `sub_component` — exactly like `preinstall-config`:

```jsonc
// vendor/oniro/hybris_generic/bundle.json
"sub_component": [
  "//vendor/oniro/hybris_generic/preinstall-config:preinstall-config",
  "//vendor/oniro/oniro-haps:oniro_custom_haps",
  ...
]
```

Each generated `ohos_prebuilt_etc` therefore carries the product's `part_name`
(`product_${device_name}` — `product_hybris_generic`, `product_emulator_x86_64`, `product_emulator_arm64`),
so it is gathered by that component. For the app store and FlorisBoard
`applications/standard/hap` stays a pristine OpenHarmony mirror — they only add
bundles, so nothing there needs patching. Adding the set to another product is a
one-line `sub_component` addition.

`BUILD.gn` generates targets only when `oniro_install_custom_haps` is true, so
with the default `false` the group is empty and the image gets no Oniro-built
HAP. The same arg drives `preinstall-config`, which regenerates
`install_list.json` from `oniro-haps.json` so BMS actually preinstalls the added
bundles (see `gen_preinstall_list.py`). The camera, settings data, Settings and
SceneBoard get no new entry there: they take over bundles the committed list already
carries.

The set also makes FlorisBoard the **default keyboard**: `oniro_haps.para`
overrides `persist.sys.default_ime` from `/vendor/etc/param`, and the app is
preinstalled as non-removable. A user's own keyboard choice is stored in `/data`
and kept, so on an updated device the default changes only for fresh user data.

Why off by default: these apps are built from sources outside this repository
under licences that differ from the product's own — the app store is
**GPL-3.0-or-later**. Shipping them in the default image would put that
obligation on every consumer of the image, so the release ships the stock HAP
set and leaves the choice to whoever builds.

## No committed binaries — clone & build

The `.hap` files under `haps/` are **not committed** (`haps/.gitignore`). Only
source + provenance live in git, matching the Eclipse release model (no published
binaries; the consumer reproduces locally). Build them from the pinned remotes:

```bash
# 1. Clone each app from its pinned remote (oniro-haps.json) and build it
#    (writes haps/*.hap). REQUIRED whenever you opt in below — with the HAPs
#    missing, ninja fails on the prebuilt_etc `source` input.
bash vendor/oniro/oniro-haps/build-oniro-haps.sh

# 2. Build the image WITH the set — it copies the just-built HAPs into
#    system.img and adds their preinstall entries.
#    (Run from your OHOS build environment; if you build inside a container,
#    exec into it first, e.g. `docker exec -u root -w /home/openharmony/workdir <container> ...`.)
./build.sh --product-name hybris_generic --ccache \
    --gn-args "oniro_install_custom_haps=true"

# A plain build omits the set entirely and needs neither step 1 nor the arg:
./build.sh --product-name hybris_generic --ccache
```

The driver clones each app's pinned `git`+`branch`+`sha` into
`out/oniro-haps/src/<app>` (cached, reused when already at the pinned sha), so the
build never depends on local working-tree state. This needs network (git clone +
`ohpm install` on a fresh clone). An app may instead give a `path` relative
to the tree root, if its source lives in the tree: the vendor repo's commit is
then its pin, and the driver copies it into the same cache first, so hvigor's
outputs never land in the tree. No app uses this today. Flags: `--app <name>`, `--skip <name>`
(both repeatable), `--force-deps`, `--skip-deps`, `--sdk PATH`.

**SDK.** `--sdk` (default `$OHOS_SDK_HOME`, else `~/setup-ohos-sdk/linux`) is a
base dir holding one sub-dir per API level. The camera builds against **API 26**
and calls `@systemapi` camera members, so that level must be a *full* SDK: the
public 7.0 download strips the system APIs and fails in `CompileArkTS`. The tree
already carries one at `prebuilts/ohos-sdk/linux/26.0.0`. Command-line tools
6.1.1 (hvigor 6.24) only load SDK components with `metaVersion` 3.0.0–3.0.1, and
the 7.0 SDK declares 3.0.2, so hvigor reports "Unable to find the following
components: toolchains:26 ...". Until newer tools are available, use a copy with
the field relabelled:

```bash
cp -a prebuilts/ohos-sdk/linux/26.0.0 ~/setup-ohos-sdk/linux/26
ln -s . ~/setup-ohos-sdk/linux/26/openharmony
sed -i 's/"metaVersion": "3.0.2"/"metaVersion": "3.0.1"/' \
    ~/setup-ohos-sdk/linux/26/*/oh-uni-package.json
```

Skipping step 1 while passing the gn arg fails the image build: ninja cannot
find a HAP `source` under `haps/` (an `ohos_prebuilt_etc` missing-input error)
— re-run step 1 to fix it. Step 1 *without* the arg is a no-op for the image.

## The camera is different

`com.ohos.camera` is not an add-on. It is a rebuild of the platform's **own**
app from `applications/standard/camera`, pinned to a fork that fixes the
viewfinder controls and the saved JPEG being 90°/180° out of true. It rides the
same switch as everything else, but two keys in its descriptor entry are unique
to it:

* **`"self_signed": true`** — keep the app's own `signingConfig` instead of the
  driver's null-and-resign path, which would change both the certificate and the
  provision profile. `com.ohos.camera` has an `app_signature` entry in
  `install_list_capability.json` granting `allowAppUsePrivilegeExtension`, and
  its committed `camera.p7b` is an `os_integration` profile carrying a Camera
  distribution certificate that the generic template cannot reproduce. The app's
  own material works off-host and yields the chain the stock hap has (leaf
  *OpenHarmony Application Release*,
  `0716E4E8C9B8CEEF6A974CD2289D5C4C668A5B41FA5DF8C0542DCB72602371F5`). Re-check
  that chain after changing anything here: get it wrong and bms refuses the hap
  at first boot, the way it does the sceneboard `CallUI.hap`.

* **A per-app `build_cmd`** — the app is multi-module (`phone` and `picker`
  ship) and must be built in **release** mode; a debug build carries `ets/sourceMaps.map`
  and an unoptimised `modules.abc` and comes out ~9 MB larger than the stock hap.

Being a replacement rather than an addition also means it is the one app that
patches the mirror: it installs `app/com.ohos.camera/Camera.hap`, the same path
as the stock `camera_hap`, so exactly one of the two must be active or ninja sees
two rules writing one file. `oniro_install_custom_haps` drops the stock target in
`applications/standard/hap/BUILD.gn` (a product-scoped one-liner). **With the arg
off, the stock — rotation-buggy — camera ships.**

The picker (`cameraPicker.hap`, the `picker` module) is replaced with it. bms
installs a bundle directory as one unit and rejects modules whose
`apiReleaseType` differs. The stock sceneboard prebuilts are `Beta` (SDK
26.0.0.37), while a rebuild against the in-tree SDK is `Release`. A stock picker
next to a rebuilt camera therefore fails preinstall with `9568258 releaseType
not same`, and the camera never installs on a fresh `/data`. Updating an
existing install with only `Camera.hap` (`bm install -p`) does not hit the check,
so test this on a wiped device.

## Settings data: a replacement with Oniro defaults

`com.ohos.settingsdata` is the platform's settings provider. It seeds its
database on first startup from `resources/rawfile/default_settings.json` inside
its own hap, and reads defaults from nowhere else, so an Oniro default for a
setting means rebuilding the hap. It is built from `applications/standard/settings_data`,
pinned to a fork that

* ports the project to the current hvigor project model (the upstream one is
  still on hvigor 3.0.9 and no longer builds with the command-line tools), and
* seeds `lockscreen_sounds_enabled=0` in the per-user table: SceneBoard plays
  `lock.ogg` / `unlock.ogg` on every lock and unlock, routed as a ring tone,
  unless this key says otherwise. Add further Oniro defaults to the same file.

Defaults only apply on a fresh userdata; an existing device keeps its database.

It is signed with **`"profile": "signature/settingsdata.p7b"`**: the app's own
committed provision profile, used as-is with the public OpenHarmony test key,
instead of one generated from the template. The profile is an `os_integration`
one carrying ACLs (`MANAGE_SECURE_SETTINGS`, `INSTALL_BUNDLE`,
`MANAGE_BLUETOOTH`) and `AllowAppUsePrivilegeExtension` that the template cannot
reproduce, and its distribution certificate is what
`install_list_capability.json` pins as the bundle's `app_signature`
(`8E93863F…`). bms derives the app's fingerprint and `appId` from the profile,
not from the signing leaf, so the hap updates the stock one in place. (The stock
prebuilt is signed with a different leaf, the camera's `0716E4E8…`, whose key is
not in the tree; that does not matter for the same reason.)

Like the camera it replaces a stock hap at the same path,
`app/com.ohos.settingsdata/SettingsData.hap`, so `oniro_install_custom_haps`
also drops the stock `settingsData_hap` in `applications/standard/hap/BUILD.gn`.
**With the arg off, the stock settings data ships and the lock screen sounds
stay on.**

## Settings: the Oniro logo on the About card

Settings > About opens with a card showing the OpenHarmony logo above the
version and a "Check for updates" button. The card is Settings' own
`ScreenItemComponent` (`feature/aboutdevice`), and the logo is part of its
background image, `feature/aboutdevice/src/main/resources/base/media/video_bg.png`.
Nothing else uses that image.

`com.ohos.settings` is therefore rebuilt from `applications/standard/settings`,
pinned to a fork that

* builds in OpenHarmony mode: upstream sets `compileSdkVersion` to the string
  `"26.0.0"`, which hvigor rejects there (00306042), so the fork uses `26`, as
  the camera fork does. Like the camera, it needs the full API-26 SDK (see
  above), and
* replaces `video_bg.png` with the Oniro card.

Upstream's source is what the sceneboard prebuilt was built from: the same
`versionCode` (601001600), and a rebuild has the same entries and
`module.json`, apart from the SDK patch level and `apiReleaseType`. The
prebuilt is a **debug** build (`buildMode` debug, `ets/sourceMaps.map`, no
obfuscation), so the entry's `build_cmd` builds debug too. A release build
would apply `obfuscation-rules.txt`, which the prebuilt never ran with.

It is signed with **`"profile": "signature/settings.p7b"`** (upstream's own,
byte-identical to the profile embedded in the stock hap: `system_basic`,
`hos_system_app`, its ACLs, and `app_signature` `EB5DBE52…`) and
**`"cert"`**: a tree-relative certificate chain used instead of hapsigner's
own. It is the stock chain, a 2022 re-issue of the same public test key (leaf
`0716E4E8…`), which the camera source carries at
`applications/standard/camera/signature/OpenHarmony.cer`. The rebuilt hap
therefore carries the stock hap's exact chain and profile.

The card image (2412x1608, like the stock one) is cropped with
`ImageSize.Cover`, so a phone card (about square) keeps only the central
~1600 px, and the version and button cover the bottom ~30 %. It is the
official Reversed vertical lockup (colour mark on the brand dark `#0F0026`),
scaled only, as the Eclipse Foundation trademark policy requires
(`branding/LOGO-NOTICE.txt`). To make it again:

```bash
python3 vendor/oniro/oniro-haps/branding/make_about_card.py \
    ONIRO-Masterbrand-vertical-Reversed_color..png about_card.png
```

`oniro_install_custom_haps` drops the stock `settings_hap` in
`applications/standard/hap/BUILD.gn`, because both install
`app/com.ohos.settings/Settings.hap`. **With the arg off, the stock Settings
ships with the OpenHarmony logo.** When upstream Settings moves on, rebase the
fork and re-pin it, as for the camera.

## SceneBoard: launcher and system UI fixes

`com.ohos.sceneboard` is the launcher, system UI, lock screen and window shell.
It is built from its public source, pinned to
`eclipse-oniro4openharmony/window_scene_board`, which follows upstream's
`OpenHarmony-7.0-Release` and adds these fixes:

* apps open with an animation from their icon,
* no white strip when swiping in an open folder,
* the Control Center flashlight tile follows the torch (upstream made the tile
  work after the prebuilt was built),
* web media does not pause just after it starts (device_board_oniro issue 15),
* import paths that only resolved on a case-insensitive file system.

All four haps of `app/SceneBoard` (`SceneBoard`, `NotificationManagement`,
`ThemeService`, `ThemeComponent`) are rebuilt together, for the same
`apiReleaseType` reason as the camera picker. They are signed with upstream's
`signature/sceneboard.p7b` (byte-identical to the profile in the stock haps) and
the stock certificate chain.

Two keys are specific to this entry:

* **`"cmdtools": "26"`** — the project model needs the command-line tools 26
  (hvigor 6.26). The driver looks in `$OHOS_CMDTOOLS_26`, else
  `~/command-line-tools-26`; the other apps keep using the ones in `PATH`.
* **`"sdk_patch"`** — the source uses system interfaces that no SDK declares and
  brings a script that adds them to one. The driver runs it on a private copy of
  that API level (3.3 GB) in `out/oniro-haps/sdk/sceneboard`, never on the
  shared SDK. The level is named `26.0.0`: if your SDK dir only has the `26`
  from above, run `ln -s 26 ~/setup-ohos-sdk/linux/26.0.0`. Files the script
  reports as missing are normal: they are not part of the public source.

`hvigor-obfuscation=false` in the `build_cmd` matches the prebuilt, which is not
obfuscated.

`oniro_install_custom_haps` drops the four stock targets in
`applications/standard/hap/BUILD.gn`. **With the arg off, the stock SceneBoard
ships without these fixes.**

## Signing note

The app store requests privileged permissions (`INSTALL_BUNDLE`, etc.) and calls
system APIs, so `oniro-haps.json` pins its `apl` to `system_core`. The driver
signs any `system_basic`/`system_core` app with an `hos_system_app` provision
profile (promoted from the stock `hos_normal_app` template) — without that the
HAP installs but is flagged non-system and its system-API calls are rejected with
*"non-system app calling system api"*. See `build-oniro-haps.sh::sign_hap`.

Apps with `"self_signed": true` bypass all of this and keep their own
`signingConfig` — see [The camera is different](#the-camera-is-different).
Apps with a `"profile"` are signed with the public test key under that committed
profile instead of a generated one — see
[Settings data](#settings-data-a-replacement-with-oniro-defaults). A `"cert"`
also replaces the certificate chain — see
[Settings](#settings-the-oniro-logo-on-the-about-card).

## Provenance (Eclipse Bucket 4a)

[`oniro-haps.json`](oniro-haps.json) **is** the provenance: per app it pins the
`git` repo, `branch`, `sha`, `apl`, `license`, and the module→HAP mapping; the
top-level `build_cmd` records the build command (an app may override it with its
own `build_cmd`). Every app embeds its own `signingConfig`, and for all but the
`self_signed` ones it is **not** used — the driver nulls it, builds the unsigned
HAP, and signs deterministically with the public OpenHarmony test keys
(`developtools/hapsigner`, password `123456`) at the app's `apl`, so the result is
host-independent. No per-HAP sha256 is committed (a signed HAP carries a hapsigner
nonce and is not bit-reproducible, and Eclipse does not redistribute it); the
reproducible invariant is *pinned source sha + build-cmd*. `haps/SHA256SUMS`
(gitignored) records the checksums of a given local build for verification.

> **Release note:** the default `hybris_generic` image contains none of these
> HAPs, so the Eclipse release redistributes no Oniro-built HAP and none of the
> licences below apply to it. Their `git` sources are pinned in
> `oniro-haps.json` purely as provenance. Opting in with
> `oniro_install_custom_haps=true` makes *you* the distributor of the resulting
> image, including the app store's GPL-3.0-or-later obligations. Since the set is
> all-or-nothing, that applies even if the camera is the only part you wanted.

## Super Bright Flashlight: torch and screen light

`com.huawei.ohos.superbrightflashlight`
([eclipse-oniro4openharmony/app-SuperBrightFlashlight](https://github.com/eclipse-oniro4openharmony/app-SuperBrightFlashlight),
Apache-2.0, API 23 / runs on API 12+, apl normal) is the same app the Oniro App
Store distributes. The bundle name is kept so that store updates reach the
preinstalled copy. It has two lights:
* **Torch**: one button over the public `CameraManager.setTorchMode`, which
  needs no permission. The prebuilt 7.0 SceneBoard's Control Center flashlight
  tile is UI-only: its tap flips the icon but never calls `setTorchMode`, and
  it only mirrors torch status events. So on devices with a torch (the
  Plinius: camera VDI + camera_framework system_patch 0002) this app is how
  the user switches it. The torch stays on after the app is closed, and the
  button follows `torchStatusChange`. While the camera that owns the LED is
  open, the torch is unavailable. It is on/off only: the level API is public
  only from API 26, whose SDK the store's build toolchain cannot load yet, and
  the Plinius camera host (V1_0) has no levels anyway.
* **Screen**: the window at a chosen brightness and colour. It keeps the
  screen awake, and only the window's brightness changes.

It replaces `org.oniroproject.flashlight` (formerly
github.com/frankplus/oniro-flashlight, whose history was merged into the app's
repository).
