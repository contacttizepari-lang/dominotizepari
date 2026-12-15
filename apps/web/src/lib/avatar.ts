import { supabase } from './supabase';

/** Public URL of a profile photo stored in the "avatars" bucket (or undefined). */
export function avatarUrl(path: string | null | undefined): string | undefined {
  if (!path) return undefined;
  return supabase.storage.from('avatars').getPublicUrl(path).data.publicUrl;
}

/** Square-crops and shrinks a photo to 320×320 JPEG (about 20–40 KB: fast on 3G). */
export async function shrinkPhoto(file: File, size = 320): Promise<Blob> {
  if (!/^image\//.test(file.type)) throw new Error('Chwazi yon foto (JPG, PNG oswa WEBP).');
  if (file.size > 15 * 1024 * 1024) throw new Error('Foto a twò gwo (15 MB maksimòm).');
  const bmp = await createImageBitmap(file).catch(() => { throw new Error('Nou pa ka li foto sa a. Eseye yon lòt.'); });
  const side = Math.min(bmp.width, bmp.height);
  const canvas = document.createElement('canvas');
  canvas.width = size; canvas.height = size;
  const ctx = canvas.getContext('2d')!;
  ctx.drawImage(bmp, (bmp.width - side) / 2, (bmp.height - side) / 2, side, side, 0, 0, size, size);
  bmp.close();
  return await new Promise<Blob>((ok, ko) => canvas.toBlob(b => (b ? ok(b) : ko(new Error('Nou pa ka prepare foto a.'))), 'image/jpeg', 0.85));
}

/** Uploads to avatars/<my id>/<time>.jpg, saves the path, then removes the old photo. */
export async function uploadAvatar(uid: string, file: File, oldPath: string | null): Promise<string> {
  const blob = await shrinkPhoto(file);
  const path = `${uid}/${Date.now()}.jpg`;
  const { error } = await supabase.storage.from('avatars').upload(path, blob, { contentType: 'image/jpeg', upsert: false, cacheControl: '31536000' });
  if (error) throw new Error(/bucket|not found/i.test(error.message) ? 'Depo foto yo poko pare. Admin lan dwe kouri patch-08.' : 'Nou pa t ka voye foto a. Eseye ankò.');
  const { error: e2 } = await supabase.rpc('profile_set_avatar', { p_path: path });
  if (e2) { await supabase.storage.from('avatars').remove([path]); throw new Error('Nou pa t ka anrejistre foto a.'); }
  if (oldPath && oldPath !== path) void supabase.storage.from('avatars').remove([oldPath]);
  return path;
}

/** Removes my photo. */
export async function removeAvatar(oldPath: string | null) {
  const { error } = await supabase.rpc('profile_set_avatar', { p_path: null });
  if (error) throw new Error('Nou pa t ka retire foto a.');
  if (oldPath) void supabase.storage.from('avatars').remove([oldPath]);
}
