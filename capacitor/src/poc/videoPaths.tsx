import { registerPlugin } from "@capacitor/core";
import { useEffect, useRef, useState } from "react";

export function VideoPathA({ src, title }: { src: string; title: string }) {
  const video = useRef<HTMLVideoElement>(null);
  const [visible, setVisible] = useState(!document.hidden);

  useEffect(() => {
    if ("mediaSession" in navigator) {
      navigator.mediaSession.metadata = new MediaMetadata({
        title,
        artist: "R2 Gallery",
        album: "offline vault",
      });
      navigator.mediaSession.setActionHandler("play", () => void video.current?.play());
      navigator.mediaSession.setActionHandler("pause", () => video.current?.pause());
    }
    const onVisibility = () => {
      setVisible(!document.hidden);
      if (document.hidden) video.current?.pause();
    };
    document.addEventListener("visibilitychange", onVisibility);
    return () => document.removeEventListener("visibilitychange", onVisibility);
  }, [title]);

  return (
    <section aria-label="道A video element">
      <h2>道A: &lt;video&gt; + media-session</h2>
      <video
        ref={video}
        src={src}
        controls
        playsInline
        preload="metadata"
        style={{ width: "100%", maxHeight: "70vh", background: "#000" }}
      />
      <p>visibilitychange で明示的に止める。窓の状態: {visible ? "visible" : "hidden"}</p>
    </section>
  );
}

type R2PlayerPlugin = {
  play(options: { url: string }): Promise<void>;
  stop(): Promise<void>;
};

const R2Player = registerPlugin<R2PlayerPlugin>("R2Player");

export function VideoPathB({ src }: { src: string }) {
  const [state, setState] = useState("未再生");
  const [error, setError] = useState("");

  async function play() {
    setError("");
    setState("native play 呼び出し中");
    try {
      await R2Player.play({ url: src });
      setState("native play 呼び出し済み");
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      setState("native play 失敗");
    }
  }

  async function stop() {
    setError("");
    try {
      await R2Player.stop();
      setState("停止済み");
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }

  return (
    <section aria-label="道B native player">
      <h2>道B: 透過 WebView の下の Media3 ExoPlayer</h2>
      <p>
        Android 側の `R2PlayerPlugin` が `PlayerView` を WebView の下へ置き、再生面だけ native
        に任せる。 制御 UI は Web 側へ重ねられるかを実機で確かめる。
      </p>
      <button type="button" onClick={() => void play()}>
        native で再生
      </button>
      <button type="button" onClick={() => void stop()}>
        停止
      </button>
      <p>状態: {state}</p>
      {error ? <p role="alert">{error}</p> : null}
    </section>
  );
}
