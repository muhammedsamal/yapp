//! Fast, allocation-light fuzzy matcher inspired by fzf/nucleo.
//! Scores exact prefixes, word/camelCase boundaries, consecutive runs, and short targets.

use std::cell::RefCell;

struct DpScratch {
    dp: Vec<i32>,
    prev_col: Vec<usize>,
    bonuses: Vec<i32>,
}

thread_local! {
    static DP_SCRATCH: RefCell<DpScratch> = RefCell::new(DpScratch {
        dp: Vec::with_capacity(1024),
        prev_col: Vec::with_capacity(1024),
        bonuses: Vec::with_capacity(256),
    });
}

#[derive(Debug, Clone)]
pub struct MatchResult {
    pub score: i32,
    pub indices: Vec<usize>,
}

/// Fast ASCII-friendly subsequence check before running full scoring.
#[inline]
pub fn quick_subseq_bytes(query_lower: &[u8], target_lower: &[u8]) -> bool {
    if query_lower.is_empty() {
        return true;
    }
    if query_lower.len() > target_lower.len() {
        return false;
    }
    let mut qi = 0usize;
    let qlen = query_lower.len();
    for &b in target_lower {
        if b == query_lower[qi] {
            qi += 1;
            if qi == qlen {
                return true;
            }
        }
    }
    false
}

/// Match `query` against `target`. Returns score + matched char indices in `target`.
pub fn fuzzy_match(query: &str, target: &str) -> Option<MatchResult> {
    let q = query.trim();
    if q.is_empty() {
        return Some(MatchResult {
            score: 0,
            indices: Vec::new(),
        });
    }

    // Fast path for pure ASCII (99.9% of app names, paths, commands).
    if q.is_ascii() && target.is_ascii() {
        return fuzzy_match_ascii(q.as_bytes(), target.as_bytes());
    }

    let q_chars: Vec<char> = q.chars().flat_map(|c| c.to_lowercase()).collect();
    let t_orig: Vec<char> = target.chars().collect();
    let t_lower: Vec<char> = t_orig
        .iter()
        .map(|c| c.to_lowercase().next().unwrap_or(*c))
        .collect();

    if q_chars.len() > t_lower.len() {
        return None;
    }

    // Subsequence check + best greedy boundary-aware match.
    let mut indices = Vec::with_capacity(q_chars.len());
    let mut ti = 0usize;
    for &qc in &q_chars {
        let mut found = None;
        while ti < t_lower.len() {
            if t_lower[ti] == qc {
                found = Some(ti);
                ti += 1;
                break;
            }
            ti += 1;
        }
        indices.push(found?);
    }

    let score = score_indices(&t_orig, &indices, q_chars.len());
    Some(MatchResult { score, indices })
}

fn fuzzy_match_ascii(query: &[u8], target: &[u8]) -> Option<MatchResult> {
    if query.len() > target.len() {
        return None;
    }

    // Check subsequence first (very fast rejection).
    let mut qi = 0usize;
    let mut first_pos = 0usize;
    for (ti, &tb) in target.iter().enumerate() {
        if tb.eq_ignore_ascii_case(&query[qi]) {
            if qi == 0 {
                first_pos = ti;
            }
            qi += 1;
            if qi == query.len() {
                break;
            }
        }
    }
    if qi < query.len() {
        return None;
    }

    // Exact / prefix / substring fast bonuses and optimal alignment via bounded DP
    // when strings are reasonable length; greedy fallback for very long text (clipboard blobs).
    let qlen = query.len();
    let tlen = target.len();

    // Fast O(n) path for 1-character queries (no DP matrix needed).
    if qlen == 1 {
        let q0 = query[0].to_ascii_lowercase();
        let mut best_pos = first_pos;
        let mut best_score = i32::MIN;
        for (ti, &tb) in target.iter().enumerate().skip(first_pos) {
            if tb.to_ascii_lowercase() == q0 {
                let case_bonus = if tb == query[0] { 2 } else { 0 };
                let lead_penalty = (ti as i32).min(18) * 2;
                let s = 16 + boundary_bonus(target, ti) + case_bonus - lead_penalty;
                if s > best_score {
                    best_score = s;
                    best_pos = ti;
                }
            }
        }
        if tlen == 1 && best_pos == 0 {
            best_score += 80;
        } else if best_pos == 0 {
            best_score += 45;
        }
        best_score -= (tlen as i32) / 3;
        return Some(MatchResult {
            score: best_score,
            indices: vec![best_pos],
        });
    }

    if tlen <= 256 && qlen <= 64 {
        return Some(dp_match_ascii(query, target, first_pos));
    }

    // Greedy pass starting at best substring match if present, else first subsequence.
    let mut indices = Vec::with_capacity(qlen);
    let mut ti = first_pos;
    for &qb in query {
        let ql = qb.to_ascii_lowercase();
        while ti < tlen {
            if target[ti].to_ascii_lowercase() == ql {
                indices.push(ti);
                ti += 1;
                break;
            }
            ti += 1;
        }
    }

    let score = score_ascii_indices(target, &indices, qlen);
    Some(MatchResult { score, indices })
}

#[inline]
fn boundary_bonus(target: &[u8], idx: usize) -> i32 {
    if idx == 0 {
        return 32;
    }
    let prev = target[idx - 1];
    let curr = target[idx];
    if matches!(prev, b'/' | b'\\' | b' ' | b'-' | b'_' | b'.' | b':') {
        26
    } else if prev.is_ascii_lowercase() && curr.is_ascii_uppercase() {
        22
    } else if !prev.is_ascii_digit() && curr.is_ascii_digit() {
        14
    } else {
        0
    }
}

/// Exact Smith-Waterman-style alignment for short targets (apps, filenames, commands).
/// Finds the globally highest-scoring character alignment (e.g. "vsc" -> "Visual Studio Code").
/// Reuses thread-local scratch buffers so scoring tens of thousands of files does zero matrix allocs.
fn dp_match_ascii(query: &[u8], target: &[u8], start_at: usize) -> MatchResult {
    let qlen = query.len();
    let t_slice = &target[start_at..];
    let tlen = t_slice.len();
    const NEG_INF: i32 = -1_000_000;
    let total = qlen * tlen;

    DP_SCRATCH.with(|cell| {
        let mut scratch = cell.borrow_mut();
        let DpScratch {
            dp,
            prev_col,
            bonuses,
        } = &mut *scratch;

        dp.clear();
        dp.resize(total, NEG_INF);
        prev_col.clear();
        prev_col.resize(total, usize::MAX);
        bonuses.clear();
        bonuses.reserve(tlen);
        for i in 0..tlen {
            bonuses.push(boundary_bonus(target, start_at + i));
        }

        let q0 = query[0].to_ascii_lowercase();
        for ti in 0..tlen {
            if t_slice[ti].to_ascii_lowercase() == q0 {
                let case_bonus = if t_slice[ti] == query[0] { 2 } else { 0 };
                let lead_penalty = ((start_at + ti) as i32).min(18) * 2;
                dp[ti] = 16 + bonuses[ti] + case_bonus - lead_penalty;
            }
        }

        for (qi, &qb) in query.iter().enumerate().skip(1) {
            let ql = qb.to_ascii_lowercase();
            let row = qi * tlen;
            let prev_row = (qi - 1) * tlen;

            // Track best prefix score for non-consecutive jump with gap penalty.
            let mut best_jump_score = NEG_INF;
            let mut best_jump_idx = usize::MAX;

            for ti in qi..tlen {
                // Update best jump candidate from (ti - 1) with gap penalty.
                if ti >= 2 {
                    let cand_idx = ti - 2;
                    let cand = dp[prev_row + cand_idx];
                    if cand > NEG_INF {
                        // Decay existing best_jump_score by 1 per skipped char.
                        let decayed = if best_jump_score > NEG_INF {
                            best_jump_score - 1
                        } else {
                            NEG_INF
                        };
                        let new_cand = cand - 4; // gap open penalty
                        if new_cand >= decayed {
                            best_jump_score = new_cand;
                            best_jump_idx = cand_idx;
                        } else {
                            best_jump_score = decayed;
                        }
                    } else if best_jump_score > NEG_INF {
                        best_jump_score -= 1;
                    }
                }

                if t_slice[ti].to_ascii_lowercase() != ql {
                    continue;
                }

                let case_bonus = if t_slice[ti] == qb { 2 } else { 0 };
                let base = 16 + bonuses[ti] + case_bonus;

                // Option A: consecutive match from ti - 1
                let consec_prev = dp[prev_row + ti - 1];
                let consec_score = if consec_prev > NEG_INF {
                    consec_prev + base + 18
                } else {
                    NEG_INF
                };

                // Option B: jump from best earlier match
                let jump_score = if best_jump_score > NEG_INF {
                    best_jump_score + base
                } else {
                    NEG_INF
                };

                if consec_score >= jump_score && consec_score > NEG_INF {
                    dp[row + ti] = consec_score;
                    prev_col[row + ti] = ti - 1;
                } else if jump_score > NEG_INF {
                    dp[row + ti] = jump_score;
                    prev_col[row + ti] = best_jump_idx;
                }
            }
        }

        // Find best end column in last row
        let last_row = (qlen - 1) * tlen;
        let mut best_end = 0usize;
        let mut best_score = NEG_INF;
        for ti in (qlen - 1)..tlen {
            if dp[last_row + ti] > best_score {
                best_score = dp[last_row + ti];
                best_end = ti;
            }
        }

        // Reconstruct indices safely
        let mut indices = vec![0usize; qlen];
        let mut cur = best_end;
        for qi in (0..qlen).rev() {
            if cur >= tlen {
                break;
            }
            indices[qi] = start_at + cur;
            if qi > 0 {
                cur = prev_col[qi * tlen + cur];
            }
        }

        // Exact match / prefix / compactness bonuses
        if target.len() == qlen && indices[0] == 0 {
            best_score += 80;
        } else if indices[0] == 0 && indices[qlen - 1] == qlen - 1 {
            best_score += 45;
        }
        // Slight preference for shorter target names
        best_score -= (target.len() as i32) / 3;

        MatchResult {
            score: best_score,
            indices,
        }
    })
}

fn score_ascii_indices(target: &[u8], indices: &[usize], qlen: usize) -> i32 {
    if indices.is_empty() {
        return 0;
    }
    let mut score = (qlen as i32) * 16;
    for (i, &pos) in indices.iter().enumerate() {
        score += boundary_bonus(target, pos);
        if i > 0 {
            let gap = pos - indices[i - 1] - 1;
            if gap == 0 {
                score += 18;
            } else {
                score -= (4 + gap as i32).min(24);
            }
        }
    }
    score -= (indices[0] as i32).min(20);
    score -= (target.len() as i32).min(120) / 4;
    score
}

fn score_indices(target: &[char], indices: &[usize], qlen: usize) -> i32 {
    if indices.is_empty() {
        return 0;
    }
    let mut score = (qlen as i32) * 16;
    for (i, &pos) in indices.iter().enumerate() {
        if pos == 0 {
            score += 32;
        } else {
            let prev = target[pos - 1];
            if matches!(prev, '/' | '\\' | ' ' | '-' | '_' | '.') {
                score += 24;
            }
        }
        if i > 0 {
            let gap = pos - indices[i - 1] - 1;
            if gap == 0 {
                score += 16;
            } else {
                score -= (4 + gap as i32).min(20);
            }
        }
    }
    score - (target.len() as i32).min(120) / 4
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prefers_word_boundaries() {
        let m = fuzzy_match("vsc", "Visual Studio Code").unwrap();
        assert_eq!(m.indices, vec![0, 7, 14]);
        let exact = fuzzy_match("saf", "Safari").unwrap();
        let noisy = fuzzy_match("saf", "System Audio Filter").unwrap();
        assert!(exact.score > noisy.score);
    }

    #[test]
    fn rejects_non_subsequence() {
        assert!(fuzzy_match("xyz", "Safari").is_none());
    }
}
