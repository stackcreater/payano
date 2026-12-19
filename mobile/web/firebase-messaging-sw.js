importScripts("https://www.gstatic.com/firebasejs/10.12.0/firebase-app-compat.js");
importScripts("https://www.gstatic.com/firebasejs/10.12.0/firebase-messaging-compat.js");

firebase.initializeApp({
  apiKey: "AIzaSyCC3G9_CyA7tZLAUItvkIwPz_pOSCDC-fM",
  authDomain: "payano-49f04.firebaseapp.com",
  projectId: "payano-49f04",
  storageBucket: "payano-49f04.firebasestorage.app",
  messagingSenderId: "481933006221",
  appId: "1:481933006221:web:09eb4681f9ffb3746699c4",
  measurementId: "G-WB5NCGQW0G"
});

const messaging = firebase.messaging();

messaging.onBackgroundMessage((payload) => {
  const title = payload.notification?.title || payload.data?.title || "Payano";
  const options = {
    body: payload.notification?.body || payload.data?.body || "You have a new notification",
    icon: "/icons/Icon-192.png",
    data: payload.data || {}
  };
  self.registration.showNotification(title, options);
});
