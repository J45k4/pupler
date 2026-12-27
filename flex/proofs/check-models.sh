#!/bin/sh
# Check the full transcript, including the still-valid claims in each mutant.
set -eu
compiler=${1:-"$PWD/flexscript/build/flexscript"}
set -- signed-instant split stock product rounding product-guard discount retry timer-switch cursor-order pagination calendar conversion cost-sum cost-round
check() {
	sh flexscript/scripts/verify-models.sh "$compiler" flex/proofs/invariants.smt2 "$@"
}
check - "$@"

# Require a concrete counterexample for each claim. Timer switching has two
# distinct failure modes, losing the stop revision and overwriting a later edit.
check signed-instant --replace 'Bool (supported parsed)' 'Bool (>= parsed 0)' "$@"
check split --replace '(width start cut) (width cut stop)' '(width start cut) (width (+ cut 1) stop)' "$@"
check stock --replace '(or (= request 0) (>= request quantity))' '(>= request quantity)' "$@"
check product --replace '(* ql ph) (div small million)' '(div small million)' "$@"
check rounding --replace '(>= r 500000)' '(> r 500000)' "$@"
check product-guard --replace '(> price (div safe whole))' '(>= price (div safe whole))' "$@"
check discount --replace '(xor (< q 0) (< p 0))' '(or (< q 0) (< p 0))' "$@"
check retry --replace '(ite identical 0 (- 1))' '(ite identical 1 (- 1))' "$@"
check timer-switch --replace '(ite (distinct a b) confirmed prior)' 'prior' "$@"
check timer-switch --replace '(ite replay receipt stopped)' '(ite replay current-a stopped)' "$@"
check cursor-order --replace '(and (= a b) (< i j))' '(and (= a b) (<= i j))' "$@"
check pagination --replace '(ite more (+ offset emitted) 0)' '(ite more (+ offset emitted 1) 0)' "$@"
check calendar --replace '(* ms 625) 54)' '(* ms 625) 625)' "$@"
check conversion --replace '(define-fun low () Int (mod rest base))' '(define-fun low () Int 0)' "$@"
check cost-sum --replace '(and (> h 0) (< l 0))' 'false' "$@"
check cost-round --replace '(div (+ scaled half) divisor)' '(div scaled divisor)' "$@"
echo "Replayed 16 deliberate failures across all 15 Pupler models."
