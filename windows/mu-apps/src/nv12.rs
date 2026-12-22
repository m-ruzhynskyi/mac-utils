//! BGRA → NV12 процессором: запасной путь, когда у видеокарты нет кодировщика. BT.709, 16–235.

/// `src` — строки по `pitch` байт; `w` и `h` чётные. None — картинка короче, чем обещано.
pub fn convert(src: &[u8], pitch: usize, w: usize, h: usize) -> Option<Vec<u8>> {
    if w == 0 || h == 0 || (w | h) & 1 == 1 || pitch < w * 4 || src.len() < pitch * (h - 1) + w * 4 {
        return None;
    }
    let mut out = vec![0u8; w * h * 3 / 2];
    let (luma, chroma) = out.split_at_mut(w * h);
    for (y, line) in luma.chunks_exact_mut(w).enumerate() {
        for (o, p) in line.iter_mut().zip(src[y * pitch..].as_chunks::<4>().0) {
            let (b, g, r) = (i32::from(p[0]), i32::from(p[1]), i32::from(p[2]));
            *o = ((47 * r + 157 * g + 16 * b + 128) / 256 + 16) as u8;
        }
    }
    for (y, line) in chroma.chunks_exact_mut(w).enumerate() {
        let (a, b) = (&src[2 * y * pitch..], &src[(2 * y + 1) * pitch..]);
        for (x, uv) in line.as_chunks_mut::<2>().0.iter_mut().enumerate() {
            let sum = |c: usize| (i32::from(a[x * 8 + c]) + i32::from(a[x * 8 + 4 + c]) + i32::from(b[x * 8 + c]) + i32::from(b[x * 8 + 4 + c]) + 2) / 4;
            let (b, g, r) = (sum(0), sum(1), sum(2));
            uv[0] = ((-26 * r - 86 * g + 112 * b + 128 + 128 * 256) / 256).clamp(16, 240) as u8;
            uv[1] = ((112 * r - 102 * g - 10 * b + 128 + 128 * 256) / 256).clamp(16, 240) as u8;
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn one(bgr: [u8; 3]) -> [u8; 3] {
        // Отступ в строке заполнен мусором: он не должен попасть в картинку.
        let row: Vec<u8> = [bgr[0], bgr[1], bgr[2], 0].repeat(4).into_iter().chain([99; 12]).collect();
        let v = convert(&row.repeat(2), 28, 4, 2).unwrap();
        assert_eq!(v.len(), 12);
        assert!(v[..8].iter().all(|y| *y == v[0]) && v[8..].chunks(2).all(|c| c == &v[8..10]));
        [v[0], v[8], v[9]]
    }
    #[test]
    fn known_colors() {
        let near = |a: [u8; 3], b: [u8; 3]| a.iter().zip(b).all(|(x, y)| x.abs_diff(y) <= 2);
        for (bgr, yuv) in [([0, 0, 0], [16, 128, 128]), ([255; 3], [235, 128, 128]), ([0, 0, 255], [63, 102, 240]), ([0, 255, 0], [173, 42, 26]), ([255, 0, 0], [32, 240, 118])] {
            assert!(near(one(bgr), yuv), "{bgr:?} {:?}", one(bgr));
        }
    }
    #[test]
    fn short_picture() {
        assert!(convert(&[0; 31], 16, 4, 2).is_none() && convert(&[0; 32], 16, 3, 2).is_none() && convert(&[], 0, 0, 0).is_none());
        assert!(convert(&[0; 32], 16, 4, 2).is_some());
    }
}
