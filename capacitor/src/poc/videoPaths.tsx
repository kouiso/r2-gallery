import { useEffect, useRef, useState } from 'react';

export function VideoPathA({ src, title }: { src: string; title: string }) {
  const video = useRef<HTMLVideoElement>(null);
  const [visible, setVisible] = useState(!document.hidden);

  useEffect(() => {
    if ('mediaSession' in navigator) {
      navigator.mediaSession.metadata = new MediaMetadata({ title, artist: 'R2 Gallery', album: 'offline vault' });
      navigator.mediaSession.setActionHandler('play', () => void video.current?.play());
      navigator.mediaSession.setActionHandler('pause', () => video.current?.pause());
    }
    const onVisibility = () => {
      setVisible(!document.hidden);
      if (document.hidden) video.current?.pause();
    };
    document.addEventListener('visibilitychange', onVisibility);
    return () => document.removeEventListener('visibilitychange', onVisibility);
  }, [title]);

  return (
    <section aria-label="道A video element">
      <h2>道A: &lt;video&gt; + media-session</h2>
      <video ref={video} src={src} controls playsInline preload="metadata" style={{ width: '100%', maxHeight: '70vh', background: '#000' }} />
      <p>visibilitychange で明示的に止める。窓の状態: {visible ? 'visible' : 'hidden'}</p>
    </section>
  );
}

export function VideoPathB() {
  return (
    <section aria-label="道B native player">
      <h2>道B: 透過 WebView の下の Media3 ExoPlayer</h2>
      <p>
        Android 側の `R2PlayerPlugin` が `PlayerView` を WebView の下へ置き、再生面だけ native に任せる。
        制御 UI は Web 側へ重ねられるかを実機で確かめる。
      </p>
    </section>
  );
}
