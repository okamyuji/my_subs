# my_subs

my_subsは自分が払っているサブスクの金額と請求日を管理するFlutterアプリです。対応OSはAndroidとiOSで、データは[shared_preferences](https://pub.dev/packages/shared_preferences)を使って端末に保存します。iOS版は利用者のiCloud（CloudKitの非公開データベース）を通して、同じApple IDの端末どうしで同期します。開発者が運営するサーバーへは送りません。OSの[Android自動バックアップ](https://developer.android.com/identity/data/autobackup)やiCloudバックアップには、ほかのアプリのデータと同じく含まれます。

## できること

- サブスクを名前、カテゴリ、金額（円）、周期（毎月・3か月・半年・毎年）、初回請求日で登録します。
- 一覧画面には今月の支払額、月額換算、年額換算の合計が出ます。初回請求日が未来の件は請求が始まるまで換算合計に含めません。
- カレンダー画面は請求日のある日に印を付けます。日付を押すとその日に請求されるサブスクが下に並びます。
- 分析画面はカテゴリごとの月額換算を横棒と割合で表示します。
- 請求日の当日、1日前、3日前、7日前のいずれかの9:00に通知を出せます。通知はOSの繰り返し予約で出すので、アプリを開かなくても毎回届きます。予約には[flutter_local_notifications](https://pub.dev/packages/flutter_local_notifications)を使っています。
- iOS版は同じApple IDでサインインした端末どうしで登録内容を同期します。同じ件を2台で編集したときは、後に保存したほうが残ります。iCloudにサインインしていない端末では、同期せずに端末内だけで動きます。Android版は同期しません。
- 初回請求日が未来の件は開始前の3回分だけを単発で予約します。開始後に一度アプリを開くと繰り返し予約へ切り替わります。iOSの予約上限（64件）に合わせて、全体を60件までに抑えています。
- Androidの設定からアプリを強制停止すると、OSが通知の予約を取り消します（[Android 15の動作変更](https://developer.android.com/about/versions/15/behavior-changes-all#enhanced-stop-states)）。次にアプリを開くと予約し直しますが、止まっている間の通知は届きません。強制停止の後はアプリを一度開いてください。

## 開発環境の準備

Flutter 3.50.0で開発しています。リポジトリを取得したら、git hookを有効にしてください。

```bash
flutter pub get
git config core.hooksPath .githooks
```

iOS実機向けにビルドするときは、Apple DeveloperのTeam IDを`ios/Flutter/DevelopmentTeam.xcconfig`に`DEVELOPMENT_TEAM = <Team ID>`の形で書きます。このファイルは`.gitignore`の対象です。Xcodeの署名画面でチームを選ぶと`project.pbxproj`にTeam IDが書き込まれてしまうので、署名画面での選択は避けてください。

pre-commitは非公開ファイルの確認、フォーマット、静的解析、テスト、カバレッジ80%以上の判定を順に実行します。pre-pushは履歴全体の非公開ファイルの確認と、接続中のAndroidエミュレータでのE2Eテストを実行するので、push前にエミュレータを起動しておいてください。続けて`tool/ios_test.sh`が使い捨てのiOSシミュレータを作り、Swiftの単体テストとE2Eテストを実行してから消します。このためpushにはmacOSとXcodeが必要です。E2Eテストはアプリのデータを消してアンインストールするため、実機では実行しません。GitHub Actionsのワークフローは、mainへのpushとpull requestごとにpre-commitと同じ検証を実行します。加えて、履歴全体の非公開ファイルの確認、その確認のテスト、セキュリティスキャン、debug APKのビルドが対象です。iOSのジョブはmacOSのランナーでiOSシミュレータ向けのビルドだけを確かめます。シミュレータとエミュレータを使うテストはCIで実行せず、pre-pushだけで実行します。

### iCloud同期の準備

iOS版の対応OSは17.0以上です。同期には[CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5)を使い、レコード型`Subscription`（項目`json`は文字列、`updatedAt`は日時）をゾーン`Subscriptions`に置きます。

1. 開発者アカウントでiCloudコンテナ`iCloud.work.okamyuji.mySubs`を作ります。
2. 上で書いた`DevelopmentTeam.xcconfig`の状態で、iCloudにサインインした端末へDebugビルドを入れ、購読を1件保存します。開発環境にレコード型`Subscription`が作られます。
3. 最初に本番へ反映する前に、CloudKit Consoleでレコード型と項目の名前と型を見直します。
4. CloudKit Consoleでスキーマを本番環境へ反映します。反映を忘れると配布した版で同期が動かないので、リリースの前に必ず行います。

本番に反映したスキーマで許される変更は項目の追加だけで、項目の削除、名前の変更、型の変更はできません。

## アプリアイコン

アイコンの元絵は`tool/icon/gen.py`の中にSVGとして書いてあります。`python3 tool/icon/gen.py`を実行すると、iOS用のIcon Composer形式（`ios/Runner/AppIcon.icon`）と、Android用のアダプティブアイコン（前景・背景・テーマ用モノクロ）および旧形式のPNGが作り直されます。実行には[librsvg](https://wiki.gnome.org/Projects/LibRsvg)の`rsvg-convert`が必要です。

## 候補チップのファイル

追加画面の上部にはよく使うサービスを選ぶ候補チップを出せます。候補は`assets/private/presets.json`に次の形式で書きます。

```json
[
  { "name": "サービス名", "category": "video", "intervalMonths": 1 }
]
```

`category`には`video`、`music`、`software`、`cloud`、`news`、`game`、`life`、`other`のいずれかを指定します。このファイルは個人の利用状況を含むため、`.gitignore`の対象です。誤って`git add -f`した場合も、pre-commitがcommitを止めます。ファイルが無いときは、候補チップを出さずにアプリが動作します。

## ライセンス

MIT Licenseで公開しています。全文は[LICENSE](LICENSE)を参照してください。
