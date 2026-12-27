; Independent integer models for the compositions that span several
; Flexscript contracts. Each set of premises must be satisfiable. Each
; negated claim must be unsatisfiable, including at the support boundaries.
(set-option :timeout 20000)
(set-logic QF_NIA)
(define-fun safe () Int 9007199254740991)
(define-fun million () Int 1000000)
(define-fun imin ((a Int) (b Int)) Int (ite (< a b) a b))
(define-fun imax ((a Int) (b Int)) Int (ite (> a b) a b))
(define-fun width ((a Int) (b Int)) Int (imax 0 (- b a)))
(define-fun clip ((a Int) (b Int) (lo Int) (hi Int)) Int
  (width (imax a lo) (imin b hi)))

; After calendar parsing, timezone adjustment and negative-remainder
; normalization must retain the exact UTC instant, including -1 ms.
(echo "signed-instant")
(push)
(declare-const wall Int)
(declare-const offset Int)
(assert (and (<= (- 62135596800000) wall 253402300799999) (<= (- 1439) offset 1439)))
(define-fun utc () Int (- wall (* offset 60000)))
(define-fun supported ((x Int)) Bool (<= (- 62135596800000) x 253402300799999))
(define-fun parsed () Int (ite (supported utc) utc (- 62135596800001)))
(define-fun admitted () Bool (supported parsed))
; Flexscript division truncates toward zero. SMT-LIB div rounds down.
(define-fun whole () Int (ite (< parsed 0) (- (div (- parsed) 1000)) (div parsed 1000)))
(define-fun remainder () Int (- parsed (* whole 1000)))
(define-fun seconds () Int (ite (< remainder 0) (- whole 1) whole))
(define-fun fraction () Int (ite (< remainder 0) (+ 1000 remainder) remainder))
(check-sat)
(assert (not (and
  (= admitted (supported utc))
  (=> admitted (and (<= 0 fraction 999) (= utc (+ (* seconds 1000) fraction))))
  (=> (= utc (- 1)) (and admitted (= seconds (- 1)) (= fraction 999)))
  (=> (not admitted) (= parsed (- 62135596800001))))))
(check-sat)
(pop)

(echo "split")
(push)
(declare-const start Int)
(declare-const cut Int)
(declare-const stop Int)
(declare-const lo Int)
(declare-const hi Int)
(assert (and (<= (- 62135596800000) start) (< start cut) (< cut stop)
             (< stop 253402300800000) (<= lo hi)))
(check-sat)
(assert (not (and
  (<= (width start stop) safe)
  (= (width start stop) (+ (width start cut) (width cut stop)))
  (= (clip start stop lo hi) (+ (clip start cut lo hi) (clip cut stop lo hi))))))
(check-sat)
(pop)

(echo "stock")
(push)
(declare-const quantity Int)
(declare-const request Int)
(assert (and (< 0 quantity) (<= quantity safe) (<= 0 request) (<= request safe)))
(define-fun full () Bool (or (= request 0) (>= request quantity)))
(define-fun stored () Int (ite full quantity (- quantity request)))
(define-fun spent () Int (ite (= request 0) quantity (imin request quantity)))
(define-fun available () Int (ite full 0 stored))
(check-sat)
(assert (not (and
  (<= 0 available quantity)
  (= quantity (+ available spent))
  (= quantity (ite full stored (+ stored spent))))))
(check-sat)
(pop)

; The operands are nonnegative magnitudes of signed millionths. The two
; components of each are its quotient and remainder in base one million.
(echo "product")
(push)
(declare-const qh Int)
(declare-const ql Int)
(declare-const ph Int)
(declare-const pl Int)
(define-fun q () Int (+ (* qh million) ql))
(define-fun p () Int (+ (* ph million) pl))
(define-fun small () Int (* ql pl))
(define-fun micros () Int (+ (* qh p) (* ql ph) (div small million)))
(define-fun tail () Int (mod small million))
(assert (and (<= 0 qh) (<= 0 ph) (<= 0 ql) (< ql million) (<= 0 pl) (< pl million)
             (<= q safe) (<= p safe) (<= (* qh p) safe)))
(check-sat)
(assert (not (and
  (= (* q p) (+ (* micros million) tail))
  (<= 0 small safe)
  (<= 0 (* ql ph) safe)
  (<= 0 micros 9223372036854775807)
  (= (or (> micros safe) (and (= micros safe) (> tail 0))) (> (* q p) (* safe million))))))
(check-sat)
(pop)

; Round magnitude once. A half tie rounds away from zero. The remainder
; of a millionth contributes only when the target is itself a millionth.
(define-fun units ((n Int) (r Int) (d Int)) Int
  (ite (= d 1) (+ n (ite (>= r 500000) 1 0)) (div (+ n (div d 2)) d)))
(define-fun exact-round ((n Int) (r Int) (d Int)) Bool
  (let ((error (- (* (units n r d) d million) (+ (* n million) r))))
    (and (< (- (* d 500000)) error) (<= error (* d 500000)))))
(echo "rounding")
(push)
(declare-const n Int)
(declare-const r Int)
(assert (and (<= 0 n safe) (<= 0 r) (< r million) (or (< n safe) (= r 0))))
(check-sat)
(assert (not (and (exact-round n r 1) (exact-round n r 100)
                  (exact-round n r 1000) (exact-round n r 10000)
                  (exact-round n r 1000000))))
(check-sat)
(pop)

; The early rejection in money_micros must never discard a representable
; product, and the multiplication after the guard must be safe.
(echo "product-guard")
(push)
(declare-const whole Int)
(declare-const price Int)
(declare-const fraction Int)
(assert (and (<= 1 whole) (<= 0 price safe) (<= 0 fraction) (< fraction million)
             (<= (+ (* whole million) fraction) safe)))
(define-fun reject () Bool (> price (div safe whole)))
(check-sat)
(assert (not (and
  (= reject (> (* whole price) safe))
  (=> reject (> (* (+ (* whole million) fraction) price) (* safe million))))))
(check-sat)
(pop)

; Equal magnitudes reach the same rounding decision for both signs.
; Negating either nonzero factor reverses the signed contribution.
(echo "discount")
(push)
(declare-const weight Int)
(declare-const price Int)
(declare-const amount Int)
(define-fun signed ((q Int) (p Int) (u Int)) Int
  (ite (xor (< q 0) (< p 0)) (- u) u))
(assert (and (<= (- safe) weight safe) (<= (- safe) price safe) (<= 0 amount safe)
             (=> (or (= weight 0) (= price 0)) (= amount 0))))
(check-sat)
(assert (not (and
  (= 0 (+ (signed weight price amount) (signed weight (- price) amount)))
  (= 0 (+ (signed weight price amount) (signed (- weight) price amount))))))
(check-sat)
(pop)

; Induction over deliveries of one fixed session and operation ID. A new
; operation has no entry and zero commits. The commit and publication are
; serialized. A rotated session never becomes current again.
(echo "retry")
(push)
(declare-const live Bool)
(declare-const recorded Bool)
(declare-const identical Bool)
(declare-const successful Bool)
(declare-const rotate Bool)
(declare-const writes Int)
(define-fun retry-invariant ((current Bool) (present Bool) (n Int)) Bool
  (and (<= 0 n 1) (=> current (= present (= n 1)))))
(assert (retry-invariant live recorded writes))
(define-fun action () Int
  (ite live (ite recorded (ite identical 0 (- 1)) 1) (- 1)))
(define-fun committed () Bool (and (= action 1) successful))
(define-fun next-writes () Int (+ writes (ite committed 1 0)))
(define-fun next-live () Bool (and live (not rotate)))
(define-fun retained () Bool (and next-live (or recorded committed)))
(check-sat)
(assert (not (and
  (retry-invariant true false 0)
  (retry-invariant next-live retained next-writes)
  (=> (or recorded (not live) (not successful)) (= next-writes writes))
  (= (= action 0) (and live recorded identical))
  (=> (and live (not recorded) successful) (= next-writes 1)))))
(check-sat)
(pop)

; Switch A to B, then edit A and stop B. A reply can be replayed after
; other writes. The saved version for A must still be the switch version.
; A true conflict blocks its group. With no intervening write it must drain.
(echo "timer-switch")
(push)
(declare-const a Int)
(declare-const b Int)
(declare-const prior Int)
(declare-const clock Int)
(declare-const started Int)
(declare-const current-a Int)
(declare-const current-b Int)
(declare-const replay Bool)
(assert (and (<= 1 a safe) (<= 1 b safe) (distinct a b)
             (<= (- 62135596800000) prior 253402300799998)
             (<= 0 clock 253402300799999) (<= 0 started 253402300799999)))
(define-fun stopped () Int (imax (+ prior 1) clock))
(assert (and (<= stopped current-a 253402300799999)
             (<= started current-b 253402300799999)))
(define-fun receipt () Int stopped)
(define-fun confirmed () Int (ite replay receipt stopped))
(define-fun edit-version () Int (ite (distinct a b) confirmed prior))
(define-fun edit-ok () Bool (= current-a edit-version))
(define-fun stop-ok () Bool (and edit-ok (= current-b started)))
(check-sat)
(assert (not (and
  (< prior stopped)
  (= edit-ok (= current-a stopped))
  (= stop-ok (and (= current-a stopped) (= current-b started)))
  (=> (> current-a stopped) (not edit-ok))
  (=> (> current-b started) (not stop-ok)))))
(check-sat)
(pop)

; On a stable set with unique IDs this is a strict, total ordering. It
; puts every earlier result on the excluded side of the final cursor.
(echo "cursor-order")
(push)
(define-fun older ((a Int) (i Int) (b Int) (j Int)) Bool
  (or (< a b) (and (= a b) (< i j))))
(declare-const a Int)
(declare-const b Int)
(declare-const c Int)
(declare-const i Int)
(declare-const j Int)
(declare-const k Int)
(assert (and (> i 0) (> j 0) (> k 0)))
(check-sat)
(assert (not (and
  (not (older a i a i))
  (=> (not (= i j)) (xor (older a i b j) (older b j a i)))
  (=> (and (older a i b j) (older b j c k)) (older a i c k)))))
(check-sat)
(pop)

; Induction over the rank in the filtered sequence. Starting with an
; empty prefix, a nonterminal step covers precisely the next contiguous
; block, makes progress, and leaves fewer results. A terminal step leaves
; no uncovered rank. The page size need not stay constant.
(echo "pagination")
(push)
(declare-const n Int)
(declare-const offset Int)
(declare-const limit Int)
(declare-const rank Int)
(assert (and (<= 0 offset n) (> limit 0) (>= rank 0)))
(define-fun emitted () Int (imin limit (- n offset)))
(define-fun more () Bool (> (- n offset) limit))
(define-fun resume () Int (ite more (+ offset emitted) 0))
(define-fun prior () Bool (< rank offset))
(define-fun here () Bool (and (>= rank offset) (< (- rank offset) limit) (< rank n)))
(define-fun future () Bool (and more (<= resume rank) (< rank n)))
(check-sat)
(assert (not (and
  (= (+ (ite prior 1 0) (ite here 1 0) (ite future 1 0)) (ite (< rank n) 1 0))
  (=> more (and (< offset resume n) (= emitted limit) (< (- n resume) (- n offset))))
  (=> (not more) (and (= 0 resume) (= n (+ offset emitted)))))))
(check-sat)
(pop)

; A Julian day encoded to nine decimal places has 625 ticks per 54 ms.
; Use magnitude first to model Flexscript's truncation towards zero.
(echo "calendar")
(push)
(define-fun nearest ((a Int) (b Int)) Int
  (ite (< a 0) (- (div (+ (- a) (div b 2)) b)) (div (+ a (div b 2)) b)))
(define-fun day ((ms Int)) Int (+ 2440587500000000 (nearest (* ms 625) 54)))
(define-fun time ((d Int)) Int (nearest (* (- d 2440587500000000) 54) 625))
(declare-const ms Int)
(declare-const input Int)
(assert (and (<= (- 62135596800000) ms) (< ms 253402300800000) (<= (- safe) input safe)))
(check-sat)
(assert (not (and
  (<= (- 9223372036854775807) (- (* ms 625) 27) (+ (* ms 625) 27) 9223372036854775807)
  (<= (- 9223372036854775807) (- (* (- input 2440587500000000) 54) 312)
      (+ (* (- input 2440587500000000) 54) 312) 9223372036854775807)
  (<= 0 (day ms) safe)
  (= (time (day ms)) ms)
  (< (day ms) (day (+ ms 1))))))
(check-sat)
(pop)

; Preserve the full price product (12 decimal places) through conversion
; by a 5-place exchange rate. The low word counts 10^-17 currency units.
(define-fun base () Int 100000000000)
(define-fun exact ((h Int) (l Int)) Int (+ (* h base) l))
(define-fun normalized ((h Int) (l Int)) Bool
  (and (< (- base) l base) (=> (> h 0) (>= l 0)) (=> (< h 0) (<= l 0))))
(define-fun fits ((h Int) (l Int)) Bool
  (or (< (- safe) h safe) (and (= l 0) (or (= h safe) (= h (- safe))))))
(echo "conversion")
(push)
(declare-const h Int)
(declare-const r Int)
(declare-const rate Int)
(assert (and (<= 0 h safe) (<= 0 r) (< r million) (or (< h safe) (= r 0))
             (or (= rate 100000) (= rate 87727))))
(define-fun rest () Int (* (+ (* (mod h 100000) million) r) rate))
(define-fun high () Int (+ (* (div h 100000) rate) (div rest base)))
(define-fun low () Int (mod rest base))
(check-sat)
(assert (not (and
  (<= 0 rest 9223372036854775807)
  (normalized high low) (fits high low)
  (= (exact high low) (* (+ (* h million) r) rate)))))
(check-sat)
(pop)

(echo "cost-sum")
(push)
(declare-const a Int)
(declare-const b Int)
(declare-const c Int)
(declare-const d Int)
(assert (and (normalized a b) (normalized c d) (fits a b) (fits c d)))
(define-fun h () Int (+ a c))
(define-fun l () Int (+ b d))
(define-fun carry () Int
  (ite (or (>= l base) (and (< h 0) (> l 0))) 1
    (ite (or (<= l (- base)) (and (> h 0) (< l 0))) (- 1) 0)))
(define-fun high () Int (+ h carry))
(define-fun low () Int (- l (* carry base)))
(define-fun total () Int (+ (exact a b) (exact c d)))
(check-sat)
(assert (not (and
  (<= (- 9223372036854775807) h 9223372036854775807)
  (<= (- 9223372036854775807) l 9223372036854775807)
  (normalized high low)
  (= (exact high low) total)
  (= (fits high low) (<= (- (* safe base)) total (* safe base))))))
(check-sat)
(pop)

; The divided whole part contributes an exact multiple to the result.
; Check the remaining magnitude at every even divisor in the display and
; averaging range. The signed implementation reflects negative values.
(echo "cost-round")
(push)
(declare-const half Int)
(declare-const factor Int)
(declare-const r Int)
(declare-const t Int)
(define-fun divisor () Int (* 2 half))
(assert (and (<= 5000 half 1826029500000) (<= 1 factor 3044)
             (<= 0 r) (< r divisor) (<= 0 t) (< t base)))
(define-fun scaled () Int (+ (* r factor) (div (* t factor) base)))
(define-fun rounded () Int (div (+ scaled half) divisor))
(define-fun error () Int (- (* rounded divisor base) (* (exact r t) factor)))
(check-sat)
(assert (not (and
  (<= (* t factor) 9223372036854775807)
  (<= (+ scaled half) 9223372036854775807)
  (< (- (* half base)) error) (<= error (* half base)))))
(check-sat)
(pop)
