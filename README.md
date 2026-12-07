# easyLoader (eLoader)

A minimal iOS sideloader: installs `.ipa` files straight onto your iPhone,
signed with your Apple ID (a free account is enough). A stripped-down port of
[SideStore](https://github.com/SideStore/SideStore).

## How it works

1. Sign in with your Apple ID ([SideSign](https://github.com/SideStore/SideSign), 2FA supported).
2. eLoader re-signs the IPA with your developer certificate and provisioning profile.
3. [minimuxer](https://github.com/SideStore/minimuxer) installs the app on the same
   device over a [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044)
   tunnel using a pairing file.

## Requirements

- macOS + Xcode 15+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- `python3`
- An iPhone on iOS 15+ paired with the Mac (cable → "Trust")
- On the iPhone: the LocalDevVPN app

## Run it on your phone

```sh
git clone --recursive https://github.com/czmoku/eLoader.git
cd eLoader
```

Set your `DEVELOPMENT_TEAM` in `project.yml`, and the bundle ID if needed
(`com.pczmok.eloader`; change `BUNDLE` in the `scripts/` files too).

Connect your iPhone and run:

```sh
./scripts/deploy.sh --launch
```

The script builds the project, installs eLoader and pushes the pairing file
from the Mac.

In the app: enable LocalDevVPN, sign in with your Apple ID, pick a `.ipa` file.

## License

[AGPL-3.0](LICENSE)
