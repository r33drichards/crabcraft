(require '[clojure.edn :as edn] '[clojure.string :as str] '[crab.vcs :as vcs])
(import '[java.nio.file Files StandardCopyOption])
(def dir (first *command-line-args*))
(def source (str (slurp "src/crab/vcs.clj") "\n"))
(defn answer [body]
  (if (str/starts-with? body source)
    (let [expr (str/trim (subs body (count source)))]
      (if (= expr "(doseq [s schema] (println \"CVSQL\" s))")
        (with-out-str (doseq [s vcs/schema] (println "CVSQL" s)))
        (let [[op marker [p & args]] (edn/read-string expr)]
          (assert (= ['println "CVSQL" 'plan] [op marker p]))
          (with-out-str (println "CVSQL" (apply vcs/plan args))))))
    (let [fixture "(println (+ 20 22))\n(println \"CV_AGENT_DONE\")\n"]
      (assert (= fixture body))
      (with-out-str (load-string fixture)))))
(let [path #(java.io.File. dir %)
      req (path "request") tmp (path "reply.tmp") out (path "reply")]
  (loop []
    (if (.exists req)
      (let [result (answer (slurp req))]
        (Files/delete (.toPath req))
        (spit tmp result)
        (Files/move (.toPath tmp) (.toPath out) (into-array [StandardCopyOption/ATOMIC_MOVE])))
      (Thread/sleep 10))
    (recur)))
