import React from "react";
import { createRoot } from "react-dom/client";
import {
  IonApp,
  IonContent,
  IonHeader,
  IonPage,
  IonTitle,
  IonToolbar,
  setupIonicReact,
} from "@ionic/react";
import "@ionic/react/css/core.css";
import "@ionic/react/css/normalize.css";
import "@ionic/react/css/structure.css";
import "@ionic/react/css/typography.css";
import { PocHome } from "./pocHome";

setupIonicReact();

createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <IonApp>
      <IonPage>
        <IonHeader>
          <IonToolbar>
            <IonTitle>R2 Gallery PoC</IonTitle>
          </IonToolbar>
        </IonHeader>
        <IonContent>
          <PocHome />
        </IonContent>
      </IonPage>
    </IonApp>
  </React.StrictMode>,
);
