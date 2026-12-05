import type { CapacitorConfig } from '@capacitor/cli';

const config: CapacitorConfig = {
  appId: 'app.r2gallery',
  appName: 'R2 Gallery',
  webDir: 'dist',
  android: {
    allowMixedContent: false,
  },
};

export default config;
