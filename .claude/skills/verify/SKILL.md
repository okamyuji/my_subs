---
name: verify
description: my_subsをiOSシミュレーターで起動し、購読の追加、表示、編集、削除を通して確かめる。画面、保存、同期の動きを変えたら、出す前に使う。文書や単体テストだけの変更では使わない。
---

リポジトリの直下で、次の順に実行する。シェルの変数は呼び出しをまたぐと消えるので、続けて使うコマンドは1回にまとめるか、値を控えて設定し直す。実機とMac版は利用者の購読データを持つので、頼まれたときだけ使う。

1. シミュレーターを起動し、結合テストを流す。

   ```sh
   flutter pub get
   id=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for v in json.load(sys.stdin)["devices"].values() for d in v if d["name"].startswith("iPhone")))')
   xcrun simctl bootstatus "$id" -b
   flutter test integration_test/app_test.dart -d "$id"
   ```

2. 変えた画面を開き、スクリーンショットを撮って目で確かめる。

   ```sh
   flutter build ios --simulator --debug
   xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app
   xcrun simctl launch "$id" "$(defaults read "$PWD/build/ios/iphonesimulator/Runner.app/Info" CFBundleIdentifier)"
   sleep 5; xcrun simctl io "$id" screenshot /tmp/my_subs-verify.png
   ```

   入れた直後は通知の許可を聞く画面が全体を隠す。Simulatorのアプリで「許可しない」を押してから撮り直す。隠れたままの画像を、画面を確かめた証拠にしない。

3. 壊しにいく。空の名前、0円と大きな金額、長い名前、保存の直後の再起動、文字サイズの拡大、ダークモードから、変更に関わるものを選ぶ。

   ```sh
   xcrun simctl ui "$id" appearance dark; xcrun simctl ui "$id" content_size accessibility-extra-large
   sleep 2; xcrun simctl io "$id" screenshot /tmp/my_subs-verify-large.png
   ```

4. 表示の設定を戻し、`xcrun simctl shutdown "$id"`で終える。

   ```sh
   xcrun simctl ui "$id" appearance light; xcrun simctl ui "$id" content_size large
   xcrun simctl shutdown "$id"
   ```

5. シミュレーターではiCloud同期を確かめられない。同期を変えたら、実機での確認が要ることを報告に書く。

6. 実行したコマンドと出力を報告する。起動やビルドの失敗は、そのまま書く。
