// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package hostio

// Systematic Cauchy Reed-Solomon erasure coding over GF(2^8) with primitive
// polynomial x^8 + x^4 + x^3 + x^2 + 1 (0x11d). Supports up to 32 data shards
// and 16 parity shards. Every square submatrix of the Cauchy encoding matrix
// C[p][d] = inv(p ^ (RSMaxParity + d)) is non-singular, so any k received
// shards out of k+m reconstruct all missing data shards.

const (
	RSMaxData   = 32
	RSMaxParity = 16
)

var (
	gfExp      [512]byte
	gfLog      [256]byte
	gfInv      [256]byte
	gfMulTable [256][256]byte
	rsCauchy   [RSMaxParity][RSMaxData]byte
)

func init() {
	x := 1
	for i := 0; i < 255; i++ {
		gfExp[i] = byte(x)
		gfExp[i+255] = byte(x)
		gfLog[x] = byte(i)
		x <<= 1
		if x&0x100 != 0 {
			x ^= 0x11d
		}
	}
	for a := 1; a < 256; a++ {
		gfInv[a] = gfExp[255-int(gfLog[a])]
		for b := 1; b < 256; b++ {
			gfMulTable[a][b] = gfExp[int(gfLog[a])+int(gfLog[b])]
		}
	}
	for p := 0; p < RSMaxParity; p++ {
		for d := 0; d < RSMaxData; d++ {
			rsCauchy[p][d] = gfInv[byte(p)^byte(RSMaxParity+d)]
		}
	}
}

func gfMulAdd(dst, src []byte, coeff byte) {
	if coeff == 0 {
		return
	}
	n := min(len(dst), len(src))
	if coeff == 1 {
		for i := 0; i < n; i++ {
			dst[i] ^= src[i]
		}
		return
	}
	row := &gfMulTable[coeff]
	for i := 0; i < n; i++ {
		dst[i] ^= row[src[i]]
	}
}

// RSEncodeParity computes parity shard parityIdx (0 <= parityIdx < m) into dst
// from the k source shards (each conceptually zero-padded to len(dst)).
func RSEncodeParity(dst []byte, shards [][]byte, parityIdx int) bool {
	k := len(shards)
	if k <= 0 || k > RSMaxData || parityIdx < 0 || parityIdx >= RSMaxParity || len(dst) == 0 {
		return false
	}
	clear(dst)
	coeffs := &rsCauchy[parityIdx]
	for d, s := range shards {
		gfMulAdd(dst, s, coeffs[d])
	}
	return true
}

// RSReconstruct recovers all missing data shards in a block of k data shards
// given:
//   - data: length k slice; present shards are non-nil, missing shards are nil
//   - parity: map-like slices parityIdx[j] and parityData[j] for received parities
//   - shardLen: target uniform shard byte length
//
// Returns reconstructed slices in the same order as missing data indices, and
// the corresponding data indices. Returns ok=false if fewer than missing parity
// shards are supplied or inputs are invalid.
func RSReconstruct(data [][]byte, parityIdx []int, parityData [][]byte, shardLen int) (missingIdx []int, recovered [][]byte, ok bool) {
	k := len(data)
	if k <= 0 || k > RSMaxData || shardLen <= 0 || len(parityIdx) != len(parityData) {
		return nil, nil, false
	}
	for d := 0; d < k; d++ {
		if data[d] == nil {
			missingIdx = append(missingIdx, d)
		}
	}
	r := len(missingIdx)
	if r == 0 {
		return nil, nil, true
	}
	if len(parityIdx) < r || r > RSMaxParity {
		return nil, nil, false
	}

	// Pick r distinct valid parity shards.
	var useIdx [RSMaxParity]int
	var useData [RSMaxParity][]byte
	var seen [RSMaxParity]bool
	used := 0
	for i, p := range parityIdx {
		if p < 0 || p >= RSMaxParity || seen[p] || len(parityData[i]) < shardLen {
			continue
		}
		seen[p] = true
		useIdx[used] = p
		useData[used] = parityData[i]
		used++
		if used == r {
			break
		}
	}
	if used < r {
		return nil, nil, false
	}

	// Build reduced parity vectors: Q'[a] = Q[useIdx[a]] ^ sum_{d present} C[useIdx[a]][d] * data[d].
	reduced := make([][]byte, r)
	for a := 0; a < r; a++ {
		q := make([]byte, shardLen)
		copy(q, useData[a][:shardLen])
		coeffs := &rsCauchy[useIdx[a]]
		for d := 0; d < k; d++ {
			if data[d] != nil {
				gfMulAdd(q, data[d], coeffs[d])
			}
		}
		reduced[a] = q
	}

	// Invert the r x r Cauchy submatrix A[a][b] = C[useIdx[a]][missingIdx[b]] via Gauss-Jordan.
	var mat [RSMaxParity][2 * RSMaxParity]byte
	for a := 0; a < r; a++ {
		for b := 0; b < r; b++ {
			mat[a][b] = rsCauchy[useIdx[a]][missingIdx[b]]
		}
		mat[a][r+a] = 1
	}
	for col := 0; col < r; col++ {
		pivot := -1
		for row := col; row < r; row++ {
			if mat[row][col] != 0 {
				pivot = row
				break
			}
		}
		if pivot < 0 {
			return nil, nil, false
		}
		if pivot != col {
			mat[col], mat[pivot] = mat[pivot], mat[col]
		}
		invP := gfInv[mat[col][col]]
		if invP != 1 {
			mulRow := &gfMulTable[invP]
			for j := col; j < 2*r; j++ {
				mat[col][j] = mulRow[mat[col][j]]
			}
		}
		for row := 0; row < r; row++ {
			if row == col || mat[row][col] == 0 {
				continue
			}
			factor := mat[row][col]
			mulRow := &gfMulTable[factor]
			for j := col; j < 2*r; j++ {
				mat[row][j] ^= mulRow[mat[col][j]]
			}
		}
	}

	// Recover each missing shard: D[missingIdx[b]] = sum_a invA[b][a] * reduced[a].
	recovered = make([][]byte, r)
	for b := 0; b < r; b++ {
		out := make([]byte, shardLen)
		for a := 0; a < r; a++ {
			gfMulAdd(out, reduced[a], mat[b][r+a])
		}
		recovered[b] = out
	}
	return missingIdx, recovered, true
}
