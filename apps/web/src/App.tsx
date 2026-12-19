import { lazy, Suspense, type ReactNode } from 'react';
import { Navigate, Route, Routes, useLocation } from 'react-router-dom';
import { useSession } from './lib/session';
import { InstallPrompt, OfflineBanner, Page, Spinner } from './components/ui';
import { AppFrame } from './components/frame';
import { InviteToasts } from './components/invites';
import Landing from './pages/Landing';
import { ForgotPassword, Login, NewPassword, Signup } from './pages/Auth';
import Home from './pages/Home';

// Smaller first load on 3G: secondary screens load on demand.
const Lobby = lazy(() => import('./pages/Lobby'));
const TablePage = lazy(() => import('./pages/Table'));
const Buy = lazy(() => import('./pages/Buy'));
const Stats = lazy(() => import('./pages/Stats'));
const Top10 = lazy(() => import('./pages/Top10'));
const History = lazy(() => import('./pages/History'));
const Withdraw = lazy(() => import('./pages/Withdraw'));
const Rules = lazy(() => import('./pages/Rules'));
const Admin = lazy(() => import('./pages/Admin'));
const Friends = lazy(() => import('./pages/Friends'));
const Badge = lazy(() => import('./pages/Badge'));
const ChampionshipList = lazy(() => import('./pages/Championships').then(m => ({ default: m.ChampionshipList })));
const ChampionshipPage = lazy(() => import('./pages/Championships').then(m => ({ default: m.ChampionshipPage })));

function Private({ children }: { children: ReactNode }) {
  const { session, loading } = useSession();
  const loc = useLocation();
  if (loading) return <Page><Spinner /></Page>;
  if (!session) return <Navigate to={`/konekte?next=${encodeURIComponent(loc.pathname)}`} replace />;
  return <>{children}</>;
}

export default function App() {
  const p = (el: ReactNode) => <Private>{el}</Private>;
  // Laptop: these screens get the side menu and top bar.
  const f = (el: ReactNode) => <Private><AppFrame>{el}</AppFrame></Private>;
  return (
    <>
      <OfflineBanner />
      <Suspense fallback={<Page><Spinner /></Page>}>
        <Routes>
          <Route path="/" element={<Landing />} />
          <Route path="/kont" element={<Signup />} />
          <Route path="/konekte" element={<Login />} />
          <Route path="/bliye-modpas" element={<ForgotPassword />} />
          <Route path="/nouvo-modpas" element={<NewPassword />} />
          <Route path="/reg" element={<Rules />} />
          <Route path="/akey" element={f(<Home />)} />
          <Route path="/achte" element={f(<Buy />)} />
          <Route path="/retre" element={f(<Withdraw />)} />
          <Route path="/jwe" element={f(<Lobby />)} />
          <Route path="/tab/:id" element={p(<TablePage />)} />
          <Route path="/pwofil" element={f(<Stats />)} />
          <Route path="/top10" element={f(<Top10 />)} />
          <Route path="/istwa" element={f(<History />)} />
          <Route path="/zanmi" element={f(<Friends />)} />
          <Route path="/badj" element={f(<Badge />)} />
          <Route path="/chanpyona" element={f(<ChampionshipList />)} />
          <Route path="/chanpyona/:id" element={f(<ChampionshipPage />)} />
          <Route path="/admin" element={p(<Admin />)} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </Suspense>
      <InviteToasts />
      <InstallPrompt />
    </>
  );
}
