import { lazy, Suspense, type ReactNode } from 'react';
import { Navigate, Route, Routes, useLocation } from 'react-router-dom';
import { useSession } from './lib/session';
import { InstallPrompt, OfflineBanner, Page, Spinner } from './components/ui';
import Landing from './pages/Landing';
import { Login, Signup } from './pages/Auth';
import Home from './pages/Home';

// Smaller first load on 3G: secondary screens load on demand.
const Lobby = lazy(() => import('./pages/Lobby'));
const TablePage = lazy(() => import('./pages/Table'));
const Buy = lazy(() => import('./pages/Buy'));
const Stats = lazy(() => import('./pages/Stats'));
const Top10 = lazy(() => import('./pages/Top10'));
const History = lazy(() => import('./pages/History'));
const Rules = lazy(() => import('./pages/Rules'));
const Admin = lazy(() => import('./pages/Admin'));

function Private({ children }: { children: ReactNode }) {
  const { session, loading } = useSession();
  const loc = useLocation();
  if (loading) return <Page><Spinner /></Page>;
  if (!session) return <Navigate to={`/konekte?next=${encodeURIComponent(loc.pathname)}`} replace />;
  return <>{children}</>;
}

export default function App() {
  const p = (el: ReactNode) => <Private>{el}</Private>;
  return (
    <>
      <OfflineBanner />
      <Suspense fallback={<Page><Spinner /></Page>}>
        <Routes>
          <Route path="/" element={<Landing />} />
          <Route path="/kont" element={<Signup />} />
          <Route path="/konekte" element={<Login />} />
          <Route path="/reg" element={<Rules />} />
          <Route path="/akey" element={p(<Home />)} />
          <Route path="/achte" element={p(<Buy />)} />
          <Route path="/jwe" element={p(<Lobby />)} />
          <Route path="/tab/:id" element={p(<TablePage />)} />
          <Route path="/pwofil" element={p(<Stats />)} />
          <Route path="/top10" element={p(<Top10 />)} />
          <Route path="/istwa" element={p(<History />)} />
          <Route path="/admin" element={p(<Admin />)} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </Suspense>
      <InstallPrompt />
    </>
  );
}
