# VoiceWeave · 말결

A Korean-language audio editor for macOS. Inspect a lyric against a short vocal or mixed passage, compare alternative edits, and save a separate WAV. Keep a voice track and a synchronized accompaniment for a more informative masking check.

**0.7.0 · [MIT License](LICENSE) · © 2026 kyuob.** VoiceWeave and the included LyricSplice library are MIT-licensed. See [component notes](NOTICE.md) for external dependencies.

## 처음 사용하는 분께

[Mac용 DMG 또는 ZIP](https://github.com/kyuob/VoiceWeave/releases/tag/v0.7.0)에서 앱을 응용 프로그램 폴더로 옮긴 뒤 **처음 사용하시나요?**를 누르세요. **⌘,**로 언제든 설정을 다시 열 수 있습니다.

- 완성곡은 분석용입니다. 보정하려면 보컬 WAV를 열고 파형에서 0.4~15초를 선택해 가사 한 줄을 연결하세요.
- **기기 내 대조**에서 기본 한국어 인식과 추가 받아쓰기 지원 상태를 확인합니다. 지원되는 Mac에서는 빠진 기본 음성 데이터를 Apple에서 받을 수 있습니다.
- **Codex 및 API**에서 **Codex 연결 확인**을 누르면 이 Mac의 Codex CLI가 ChatGPT 계정으로 로그인되어 있는지, 오디오 입력을 지원하는지 확인합니다. 이때 음원은 보내지 않습니다. [Codex 설치 안내](https://developers.openai.com/codex/cli/)
- **저장 및 앱 정보**에서 복구 폴더 위치와 디스크 여유 공간을 확인합니다.

## 로컬 빌드

Apple Silicon Mac에 Xcode 26 이상의 Swift 도구를 설치하고 압축을 푼 폴더에서 실행하세요. 외부 소스 저장소나 모델 가중치는 필요하지 않습니다. 앱 최소 버전은 macOS 15입니다. 기기 내 음성 인식에는 macOS 26 이상과 설치된 한국어 음성 자산이 필요합니다.

```sh
bash scripts/test.sh
bash scripts/build.sh
open "output/VoiceWeave.app"
```

1. 보컬과 반주를 같은 길이와 샘플레이트의 WAV로 준비하거나 완성곡 하나를 엽니다. **여러 곡 준비**에서는 MP3와 WAV를 개별 프로젝트로 정리할 수 있습니다.
2. 파형에서 0.4~15초 길이의 한 구절을 고르고 비교할 가사를 입력합니다.
3. **가사 대조**에서 **기기에서만 대조** 또는 **Codex로 분석**을 누르세요. 외부 분석은 앱을 시작할 때 **Codex**로 설정됩니다. **개인 API 키**를 선택하고 **개인 API로 분석**을 누르면 별도 요금이 발생할 수 있습니다. 합산본 하나만으로 발음 오류와 반주 가림을 단정하지 않습니다.
4. 보정 전후를 A/B로 비교합니다. 실제 적용한 변경만 WAV로 내보냅니다. 프로젝트를 옮길 때는 `.lyricstudio` 폴더 전체를 복사하세요. 프로젝트에 원본 오디오가 포함됩니다.

## Optional network analysis

Local playback, editing, comparison and project storage work offline. Optional Astra 6.3 analysis defaults to the installed Codex CLI with ChatGPT sign-in and audio support. It uses your Codex allowance. To use a separately billed OpenAI API account, select **개인 API 키** and enter the key for that analysis. VoiceWeave never switches automatically. Both routes send only the selected audio excerpt for analysis after confirmation. Project files can contain voices, lyrics and recognition results. Never attach them to an issue.

[Privacy and request contents](PRIVACY.md) · [Dependencies](NOTICE.md) · [Build and tests](CONTRIBUTING.md)

## 업데이트

앱 메뉴에서 **업데이트 확인…**을 열고 **확인**을 누르면 GitHub의 최신 정식 버전과 비교합니다. **자동 업데이트**는 기본으로 꺼져 있습니다. 켜면 실행할 때와 이후 하루마다 확인합니다. 새 버전의 ZIP을 내려받아 SHA-256, 앱 서명과 공증을 확인한 뒤 정상 종료할 때 설치합니다. 종료 전에 끄면 예약한 설치를 취소합니다. DMG를 직접 받으려면 확인 창의 다운로드 링크를 사용하세요.

Open **Check for Updates…** in the app menu to compare versions and get the official DMG. Automatic updates are off by default. When enabled, the app checks GitHub at launch and daily, verifies the archive digest, app signature and notarization, then installs on normal quit. Turn it off before quitting to cancel a staged update.

### Packaging an automatic update

Publish a stable `vMAJOR.MINOR.PATCH` release on GitHub with `VoiceWeave-MAJOR.MINOR.PATCH-arm64.zip` and the matching DMG. The ZIP must contain only regular files under `VoiceWeave.app/Contents/`, stored without compression, symlinks, directory entries, extra fields or data descriptors. Preserve the stapled ticket. Use the same Developer ID and bundle identifier as the running app. Test the ZIP with the update reader before publishing.
