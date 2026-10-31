import { createRoot } from 'react-dom/client';
import { App } from './App';
import '@fontsource-variable/outfit';
import './style.css';

createRoot(document.getElementById('root')!).render(<App />);

if ('serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('/sw.js').catch(() => {});
  });
}
