;; clojure -M:local demo.clj
(require '[crab.vcs :as vcs] '[crab.local :as local])

(with-open [conn (java.sql.DriverManager/getConnection "jdbc:sqlite::memory:")]
  (let [exec (local/jdbc-exec conn)
        cv (partial vcs/call exec)]
    (vcs/install! exec)
    (let [base (cv :init "mining" "Alex")
          factory (cv :init "factory" "Sam")
          first-edit (cv :commit "mining" "main" base "Alex" "Start digging"
                         {"src/miner.clj" "(def depth 12)\n"})
          fork (cv :branch "mining" "deep" first-edit "Sam")
          next-edit (cv :commit "mining" "deep" fork "Sam" "Go deeper"
                        {"src/miner.clj" "(def depth 24)\n"})]
      (cv :tag "mining" "stable" first-edit)
      (println "Projects" (cv :projects))
      (println "Factory initialized at" factory)
      (println "Mining branches" (cv :branches "mining"))
      (println "Changes" (cv :diff "mining" first-edit next-edit))
      (println "Stable source" (cv :read "mining" first-edit "src/miner.clj"))
      (println "Experimental history" (cv :log "mining" "deep")))))
