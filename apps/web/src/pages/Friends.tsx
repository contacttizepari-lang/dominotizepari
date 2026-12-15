import { useEffect, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { Avatar, Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { DemoBadge } from '../components/wallet';
import { toneOf } from './Home';
import { presenceLabel, useFriends, type Friend } from '../lib/friends';
import { useGame } from '../lib/game';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';
import { avatarUrl } from '../lib/avatar';
import { fmt, goal } from '../lib/format';

interface Found { name: string; relation: 'none' | 'friend' | 'incoming' | 'outgoing' }

export default function Friends() {
  const { friends, reload } = useFriends();
  const { myTableId, refreshMyTable } = useGame();
  const { refresh } = useSession();
  const nav = useNavigate();
  const [q, setQ] = useState('');
  const [found, setFound] = useState<Found[] | null>(null);
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const [busy, setBusy] = useState('');
  const [invited, setInvited] = useState<Record<string, boolean>>({});
  const [confirmRemove, setConfirmRemove] = useState('');

  // Search as you type (names start with what you typed).
  useEffect(() => {
    const term = q.trim();
    if (term.length < 2) { setFound(null); return; }
    const t = setTimeout(() => { void rpc<Found[]>('player_search', { p_q: term }).then(r => setFound(r ?? [])).catch(() => setFound([])); }, 300);
    return () => clearTimeout(t);
  }, [q, friends]);

  const run = async (key: string, fn: () => Promise<unknown>, ok?: string) => {
    setBusy(key); setMsg(null);
    try { await fn(); if (ok) setMsg({ ok: true, text: ok }); await reload(); }
    catch (e) { setMsg({ ok: false, text: (e as Error).message }); }
    finally { setBusy(''); }
  };
  const request = (name: string) => run('req:' + name, async () => {
    const r = await rpc<string>('friend_request', { p_name: name });
    setMsg({ ok: true, text: r === 'accepted' ? `${name} se zanmi w kounye a.` : `Demand voye bay ${name}.` });
  });
  const respond = (f: Friend, accept: boolean) => run('resp:' + f.id, () => rpc('friend_respond', { p_user: f.id, p_accept: accept }), accept ? `${f.name} se zanmi w kounye a.` : undefined);
  const remove = (f: Friend) => run('rm:' + f.id, () => rpc('friend_remove', { p_user: f.id })).then(() => setConfirmRemove(''));
  const invite = (f: Friend) => run('inv:' + f.id, async () => {
    await rpc('table_invite', { p_table: myTableId, p_friend: f.id });
    setInvited(v => ({ ...v, [f.id]: true }));
  }, `Envitasyon voye bay ${f.name}.`);
  const joinTheirs = (f: Friend) => run('join:' + f.id, async () => {
    await rpc('table_join', { p_table: f.table!.id });
    await Promise.all([refreshMyTable(), refresh()]);
    nav(`/tab/${f.table!.id}`);
  });

  const list = friends ?? [];
  const incoming = list.filter(f => f.status === 'incoming');
  const outgoing = list.filter(f => f.status === 'outgoing');
  const mine = list.filter(f => f.status === 'friend');
  const online = mine.filter(f => f.online).length;

  const relationBtn = (r: Found) => {
    if (r.relation === 'friend') return <span className="sub">Zanmi</span>;
    if (r.relation === 'outgoing') return <span className="sub">Demand voye</span>;
    if (r.relation === 'incoming') {
      const f = incoming.find(x => x.name.toLowerCase() === r.name.toLowerCase());
      return f ? <button className="btn primary small" disabled={!!busy} onClick={() => respond(f, true)}>Aksepte</button> : null;
    }
    return <button className="btn primary small" disabled={busy === 'req:' + r.name} onClick={() => request(r.name)}>+ Ajoute</button>;
  };

  return (
    <Page size="medium" nav className="friends-page">
      <TitleBar title="Zanmi" />
      <section className="fr-card stack-10">
        <label className="field">Chèche yon jwè
          <input type="search" placeholder="Tape non jwè a (2 lèt omwen)" value={q} onChange={e => setQ(e.target.value)} autoComplete="off" />
        </label>
        {found && (!found.length ? <p className="sub">Pa jwenn pèsonn ak non sa a.</p> : (
          <div className="friend-list">
            {found.map(r => (
              <div key={r.name} className="friend-row">
                <Avatar name={r.name} tone={toneOf(r.name)} />
                <div className="grow"><b>{r.name}</b></div>
                {relationBtn(r)}
              </div>
            ))}
          </div>
        ))}
        {msg && (msg.ok ? <div className="ok-box" role="status">{msg.text}</div> : <ErrorBox message={msg.text} />)}
      </section>

      {incoming.length > 0 && (
        <section className="stack-10">
          <h2 className="h2">Demand ou resevwa <span className="count-badge">{incoming.length}</span></h2>
          <div className="friend-list">
            {incoming.map(f => (
              <div key={f.id} className="friend-row">
                <Avatar name={f.name} tone={toneOf(f.name)} src={avatarUrl(f.avatar)} />
                <div className="grow"><b>{f.name}</b><div className="sub">vle vin zanmi w</div></div>
                <button className="btn primary small" disabled={!!busy} onClick={() => respond(f, true)}>Aksepte</button>
                <button className="btn outline small" disabled={!!busy} onClick={() => respond(f, false)}>Refize</button>
              </div>
            ))}
          </div>
        </section>
      )}

      <section className="stack-10">
        <h2 className="h2">Zanmi mwen {friends && <span className="sub">· {online} online</span>}</h2>
        {myTableId
          ? <p className="sub">Ou chita sou yon tab: peze "Envite" pou rele yon zanmi vin jwe avè w.</p>
          : <p className="sub">Peze "Jwe ak li" pou kreye yon tab epi envite zanmi w lan.</p>}
        {!friends ? <Spinner /> : !mine.length ? (
          <Empty>Ou poko gen zanmi. Chèche yon jwè pa non anlè a epi voye yon demand.</Empty>
        ) : (
          <div className="friend-list">
            {mine.map(f => {
              const t = f.table;
              return (
                <div key={f.id} className="friend-row">
                  <span className="av-wrap"><Avatar name={f.name} tone={toneOf(f.name)} src={avatarUrl(f.avatar)} /><i className={'dot' + (f.online ? ' on' : '')} aria-hidden /></span>
                  <div className="grow">
                    <b>{f.name}</b>
                    <div className={'sub' + (f.online ? ' green' : '')}>{presenceLabel(f)}</div>
                    {t?.status === 'waiting' && <div className="sub">Tab li: {t.size} jwè · {goal(t.mode, t.target)} · {fmt(t.stake)} {t.is_demo ? 'token demo' : 'token'} · {t.seated}/{t.size} {t.is_demo && <DemoBadge small />}</div>}
                  </div>
                  <div className="friend-actions">
                    {myTableId ? (
                      t?.id === myTableId ? <span className="sub">Sou tab ou</span>
                        : <button className="btn primary small" disabled={busy === 'inv:' + f.id || invited[f.id]} onClick={() => invite(f)}>{invited[f.id] ? 'Envite ✓' : 'Envite'}</button>
                    ) : t?.status === 'waiting' ? (
                      <button className="btn primary small" disabled={busy === 'join:' + f.id} onClick={() => joinTheirs(f)}>Antre sou tab li</button>
                    ) : (
                      <Link className="btn primary small" to={`/jwe?envite=${f.id}&non=${encodeURIComponent(f.name)}`}>Jwe ak li</Link>
                    )}
                    {confirmRemove === f.id
                      ? <button className="link-btn red" disabled={!!busy} onClick={() => remove(f)}>Wi, retire l</button>
                      : <button className="link-btn" onClick={() => setConfirmRemove(f.id)}>Retire</button>}
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </section>

      {outgoing.length > 0 && (
        <section className="stack-10">
          <h2 className="h2">Demand ou voye</h2>
          <div className="friend-list">
            {outgoing.map(f => (
              <div key={f.id} className="friend-row">
                <Avatar name={f.name} tone={toneOf(f.name)} src={avatarUrl(f.avatar)} />
                <div className="grow"><b>{f.name}</b><div className="sub">ap tann repons</div></div>
                <button className="btn outline small" disabled={!!busy} onClick={() => remove(f)}>Anile</button>
              </div>
            ))}
          </div>
        </section>
      )}
    </Page>
  );
}
