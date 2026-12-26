//! Encrypted notes. A file is `magic | salt | nonce | XChaCha20-Poly1305`, and the key comes from the password with Argon2id.
//! Every file carries its own salt, so the password alone is enough to read it, on any Mac.

use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, AeadCore, KeyInit, OsRng, Payload, rand_core::RngCore};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use std::collections::HashMap;
use std::path::Path;
use std::sync::RwLock;
use std::{fs, io};

/// The first byte is not valid UTF-8: no editor takes such a file for text.
pub const MAGIC: &[u8; 8] = b"\x89MICA1\r\n";
const HEAD: usize = 8 + 16 + 24;
type Salt = [u8; 16];

struct Open {
    password: Vec<u8>,
    salt: Salt,
    keys: HashMap<Salt, [u8; 32]>,
}

static OPEN: RwLock<Option<Open>> = RwLock::new(None);

fn derive(password: &[u8], salt: &Salt) -> Option<[u8; 32]> {
    let mut k = [0; 32];
    let p = Params::new(64 << 10, 3, 1, Some(32)).ok()?;
    Argon2::new(Algorithm::Argon2id, Version::V0x13, p).hash_password_into(password, salt, &mut k).ok()?;
    Some(k)
}

pub fn is_sealed(d: &[u8]) -> bool {
    d.starts_with(MAGIC)
}

fn salt_of(d: &[u8]) -> Option<Salt> {
    if is_sealed(d) && d.len() >= HEAD + 16 { d[8..24].try_into().ok() } else { None }
}

fn lock(k: &[u8; 32], salt: &Salt, d: &[u8]) -> Option<Vec<u8>> {
    let nonce = XChaCha20Poly1305::generate_nonce(&mut OsRng);
    let mut o = Vec::with_capacity(HEAD + d.len() + 16);
    o.extend_from_slice(MAGIC);
    o.extend_from_slice(salt);
    o.extend_from_slice(&nonce);
    let body = XChaCha20Poly1305::new(k.into()).encrypt(&nonce, Payload { msg: d, aad: &o[..24] }).ok()?;
    o.extend_from_slice(&body);
    Some(o)
}

fn unlock(k: &[u8; 32], d: &[u8]) -> Option<Vec<u8>> {
    XChaCha20Poly1305::new(k.into()).decrypt(XNonce::from_slice(&d[24..HEAD]), Payload { msg: &d[HEAD..], aad: &d[..24] }).ok()
}

/// Starts a new vault, or opens one with any of its files. Gives back a small sealed token, to check the password with next time.
/// A wrong password changes nothing.
pub fn enter(password: &[u8], proof: &[u8]) -> Option<Vec<u8>> {
    let salt = if proof.is_empty() {
        let mut s = [0; 16];
        OsRng.fill_bytes(&mut s);
        s
    } else {
        salt_of(proof)?
    };
    let k = derive(password, &salt)?;
    if !proof.is_empty() {
        unlock(&k, proof)?;
    }
    let token = lock(&k, &salt, b"mica")?;
    *OPEN.write().unwrap() = Some(Open { password: password.to_vec(), salt, keys: HashMap::from([(salt, k)]) });
    Some(token)
}

pub fn leave() {
    *OPEN.write().unwrap() = None;
}

pub fn seal(d: &[u8]) -> Option<Vec<u8>> {
    let g = OPEN.read().unwrap();
    let o = g.as_ref()?;
    lock(o.keys.get(&o.salt)?, &o.salt, d)
}

/// Plain data comes back as it is.
pub fn open(d: Vec<u8>) -> Option<Vec<u8>> {
    if !is_sealed(&d) {
        return Some(d);
    }
    let salt = salt_of(&d)?;
    if let Some(k) = OPEN.read().unwrap().as_ref()?.keys.get(&salt) {
        return unlock(k, &d);
    }
    // Sealed on another Mac, maybe with the same password.
    let mut g = OPEN.write().unwrap();
    let o = g.as_mut()?;
    let k = match o.keys.get(&salt) {
        Some(k) => *k,
        None => derive(&o.password, &salt)?,
    };
    o.keys.insert(salt, k);
    unlock(&k, &d)
}

pub fn read(p: &Path) -> io::Result<Vec<u8>> {
    open(fs::read(p)?).ok_or_else(|| io::Error::other("this note is encrypted, and can only be read in the Mica app"))
}

pub fn read_text(p: &Path) -> io::Result<String> {
    String::from_utf8(read(p)?).map_err(|_| io::Error::other("not a text file"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip() {
        let note = "# Țară 🙂\nsecret".as_bytes();
        assert!(seal(note).is_none() && open(note.to_vec()).unwrap() == note);
        let token = enter(b"parola mea", b"").unwrap();
        let (a, b) = (seal(note).unwrap(), seal(note).unwrap());
        assert!(a != b && is_sealed(&a) && !a.windows(6).any(|w| w == b"secret") && std::str::from_utf8(&a).is_err());
        assert_eq!(open(a.clone()).unwrap(), note);
        assert_eq!(open(seal(b"").unwrap()).unwrap(), b"");
        for i in 0..a.len() {
            let mut x = a.clone();
            x[i] ^= 1;
            assert!(i < 24 || open(x).is_none(), "a changed byte is noticed");
        }
        assert!(open(a[..40].to_vec()).is_none() && open(MAGIC.to_vec()).is_none());
        // A wrong password leaves the open one in place.
        assert!(enter(b"alta parola", &token).is_none() && open(a.clone()).is_some());
        // Another salt, the same password: the note still opens.
        let other = enter(b"parola mea", b"").unwrap();
        assert!(other[8..24] != token[8..24] && open(a.clone()).unwrap() == note);
        // Any file is a proof, without the token.
        leave();
        assert!(open(a.clone()).is_none() && seal(note).is_none());
        assert!(enter(b"x", &a).is_none() && enter(b"parola mea", &a).is_some() && open(a).unwrap() == note);
        leave();
    }
}
