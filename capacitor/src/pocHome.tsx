import { IonNote } from "@ionic/react";
import { VideoPathA, VideoPathB } from "./poc/videoPaths";

export function PocHome() {
  return (
    <main style={{ padding: 16 }}>
      <h1>Ionic React + Capacitor 8.6 PoC</h1>
      <IonNote>
        applicationId は Flutter 版と同じ app.r2gallery。D1 は道Aと道Bを同じ画面へ並べた試作。
      </IonNote>
      <VideoPathA
        src="https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4"
        title="D1 sample"
      />
      <VideoPathB src="https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4" />
    </main>
  );
}
