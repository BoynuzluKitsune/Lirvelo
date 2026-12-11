use unicode_normalization::UnicodeNormalization;

/// Normalizes text into a case-folded, diacritic-folded, whitespace-collapsed
/// match key suitable for fuzzy title/artist matching.
///
/// Handles Turkish Unicode casing (`İ` -> `i`, `I` -> `i`, `ı` -> `i`) and
/// strips combining dot above (`\u{0307}`) BEFORE `.to_lowercase()`, folds
/// Turkish and common Latin diacritics to ASCII, preserves non-Latin scripts
/// (CJK, Hiragana, Katakana, Hangul, Cyrillic, etc.), and collapses
/// punctuation/whitespace runs into single spaces.
pub(crate) fn normalize_match_key(input: &str) -> String {
    let mut pre_folded = String::with_capacity(input.len());
    for c in input.chars() {
        match c {
            'İ' | 'I' | 'ı' => pre_folded.push('i'),
            '\u{0307}' => {}
            'ç' | 'Ç' => pre_folded.push('c'),
            'ğ' | 'Ğ' => pre_folded.push('g'),
            'ö' | 'Ö' | 'ó' | 'Ó' | 'ò' | 'Ò' | 'ô' | 'Ô' | 'õ' | 'Õ' => {
                pre_folded.push('o');
            }
            'ş' | 'Ş' => pre_folded.push('s'),
            'ü' | 'Ü' | 'ú' | 'Ú' | 'ù' | 'Ù' | 'û' | 'Û' => pre_folded.push('u'),
            'á' | 'Á' | 'à' | 'À' | 'â' | 'Â' | 'ä' | 'Ä' | 'ã' | 'Ã' => {
                pre_folded.push('a');
            }
            'é' | 'É' | 'è' | 'È' | 'ê' | 'Ê' | 'ë' | 'Ë' => pre_folded.push('e'),
            'í' | 'Í' | 'ì' | 'Ì' | 'î' | 'Î' | 'ï' | 'Ï' => pre_folded.push('i'),
            'ñ' | 'Ñ' => pre_folded.push('n'),
            other => pre_folded.push(other),
        }
    }

    let lowered = pre_folded.to_lowercase();

    // Strip any remaining decomposed Latin combining diacritics without
    // altering non-Latin combining marks (e.g. Japanese dakuten, Cyrillic й/ё, Hangul).
    let mut stripped = String::with_capacity(lowered.len());
    let mut prev_is_latin = false;
    for c in lowered.nfd() {
        if c == '\u{0307}' {
            continue;
        }
        if ('\u{0300}'..='\u{036F}').contains(&c) {
            if prev_is_latin {
                continue;
            }
            stripped.push(c);
            continue;
        }
        prev_is_latin = c.is_ascii_alphabetic();
        stripped.push(c);
    }

    let nfc: String = stripped.nfc().collect();

    let mut out = String::with_capacity(nfc.len());
    let mut last_space = true;
    for c in nfc.chars() {
        if c.is_alphanumeric() {
            out.push(c);
            last_space = false;
        } else if !last_space {
            out.push(' ');
            last_space = true;
        }
    }

    out.trim().to_string()
}

/// Builds the SQLite expression for the Turkish alphabet's primary sort order.
pub(crate) fn turkish_sort_expression(column: &str) -> String {
    let mut expression = format!("trim(coalesce({column}, ''))");
    // Replace dotted i before lowering ASCII I. The high suffix places each
    // Turkish letter after every word beginning with its preceding letter.
    for (letter, weight) in [
        ('i', "i\u{ffff}"),
        ('\u{130}', "i\u{ffff}"),
        ('\u{131}', "i"),
        ('\u{c7}', "c\u{ffff}"),
        ('\u{e7}', "c\u{ffff}"),
        ('\u{11e}', "g\u{ffff}"),
        ('\u{11f}', "g\u{ffff}"),
        ('\u{d6}', "o\u{ffff}"),
        ('\u{f6}', "o\u{ffff}"),
        ('\u{15e}', "s\u{ffff}"),
        ('\u{15f}', "s\u{ffff}"),
        ('\u{dc}', "u\u{ffff}"),
        ('\u{fc}', "u\u{ffff}"),
    ] {
        expression = format!("replace({expression}, '{letter}', '{weight}')");
    }
    format!("lower({expression})")
}

#[cfg(test)]
mod tests {
    use super::normalize_match_key;

    #[test]
    fn turkish_uppercase_and_diacritics_fold_cleanly() {
        assert_eq!(normalize_match_key("İSTANBUL"), "istanbul");
        assert_eq!(normalize_match_key("IŞIK"), "isik");
        assert_eq!(normalize_match_key("Şarkı"), "sarki");
        assert_eq!(normalize_match_key("Çığlık"), "ciglik");
        assert_eq!(normalize_match_key("Ölüm"), "olum");
        assert_eq!(normalize_match_key("Üzgün"), "uzgun");
    }

    #[test]
    fn mixed_combining_dot_above_is_stripped() {
        assert_eq!(normalize_match_key("I\u{0307}STANBUL"), "istanbul");
        assert_eq!(normalize_match_key("i\u{0307}stanbul"), "istanbul");
        assert_eq!(normalize_match_key("İ\u{0307}ş"), "is");
    }

    #[test]
    fn common_latin_accents_and_punctuation_normalize() {
        assert_eq!(normalize_match_key("Café"), "cafe");
        assert_eq!(normalize_match_key("naïve"), "naive");
        assert_eq!(normalize_match_key("résumé"), "resume");
        assert_eq!(normalize_match_key("piñata"), "pinata");
        assert_eq!(
            normalize_match_key("  Hello,   World! -- (2024)  "),
            "hello world 2024"
        );
    }

    #[test]
    fn non_latin_scripts_are_preserved_intact() {
        assert_eq!(normalize_match_key("紅蓮華"), "紅蓮華");
        assert_eq!(normalize_match_key("アイドル"), "アイドル");
        assert_eq!(normalize_match_key("がっこう"), "がっこう");
        assert_eq!(
            normalize_match_key("YOASOBI - 夜に駆ける"),
            "yoasobi 夜に駆ける"
        );
        assert_eq!(normalize_match_key("사랑해"), "사랑해");
        assert_eq!(normalize_match_key("Привет ёжик"), "привет ёжик");
    }
}
