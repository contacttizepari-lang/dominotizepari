import { Link } from 'react-router-dom';
import { PhotoHeader } from '../components/ui';

export default function Rules() {
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/akey" label="Akèy" />
      <main className="sheet rules">
      <h1 className="h1">Règ jwèt la</h1>
      <p>2 oswa 4 jwè, chak moun pou tèt li. 7 domino pou chak.</p>
      <p>Gayan pati avan an kòmanse. Si pa gen pati avan, pi gwo doub la kòmanse.</p>
      <p>Si ou pa ka jwe, ou di <b className="green">pase</b>. A 2 jwè, ou pran nan rès domino yo jiskaske ou ka jwe.</p>
      <p><b className="green">Pa pati:</b> moun ki genyen plis pati sou kantite moun ki kreye tab la chwazi a (1 a 15 pati) pran pòt la. Si gen egalite, nou kontinye jiskaske youn devan.</p>
      <p><b className="green">Pa pwen:</b> premye moun ki rive nan objektif la (5 a 200 pwen) pran pòt la.</p>
      <table className="t">
        <thead><tr><th scope="col" style={{ width: '75%' }}>Fason pati a fini</th><th scope="col" style={{ width: '25%' }}>Pwen</th></tr></thead>
        <tbody>
          <tr><td>Bloke (pi piti pwen)</td><td>4</td></tr>
          <tr><td>Tonbe</td><td>2</td></tr>
          <tr><td>Tonbe ak doub</td><td>4</td></tr>
          <tr><td>2 kabès</td><td className="green b">8</td></tr>
        </tbody>
      </table>
      <p><b className="green">2 kabès:</b> dènye domino w lan ka ale nan tou 2 bout yo, yon mwatye chak bò. Egzanp: ak 6/2, fòk 6 la ale yon bò epi 2 a ale lòt bò a. Si se sèlman 2 a ki ka ale nan tou 2 bout yo, se yon tonbe sèlman.</p>
      <p>Yon doub pa janm fè 2 kabès. Si jwèt la bloke epi 2 moun gen menm pi piti pwen an, pèsonn pa genyen: nou bat ankò. Ou gen 45 segonn pou jwe.</p>
      <p>Lè tout moun chita, miz yo bloke. Gayan match la pran tout pòt la.</p>
      <Link className="btn primary big mt-auto" to="/jwe">Mwen konprann, ann jwe</Link>
      </main>
    </div></div>
  );
}
