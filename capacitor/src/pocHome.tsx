import { IonNote } from "@ionic/react";

export function PocHome() {
  return (
    <main style={{ padding: 16 }}>
      <h1>Ionic React + Capacitor 8.6 PoC</h1>
      <IonNote>
        applicationId は Flutter 版と同じ app.r2gallery。機能別の画面は SBI ごとの枝に乗せる。
      </IonNote>
    </main>
  );
}
