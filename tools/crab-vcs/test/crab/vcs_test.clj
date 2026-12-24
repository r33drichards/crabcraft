(ns crab.vcs-test
  (:require [clojure.data.json :as json]
            [clojure.java.io :as io]
            [clojure.test :refer [deftest is testing run-tests]]
            [crab.vcs :as vcs]
            [crab.local :refer [jdbc-exec]])
  (:import [java.lang ProcessBuilder$Redirect]
           [java.nio.file Files]
           [java.sql DriverManager]))

(defn with-wasm [wasm dir f]
  (let [builder (ProcessBuilder. ["node" "--no-warnings" "test/wasm_sqlite.mjs" wasm (str dir)])
        proc (.start (.redirectError builder ProcessBuilder$Redirect/INHERIT))]
    (try
      (with-open [out (io/writer (.getOutputStream proc) :encoding "UTF-8")
                  in (io/reader (.getInputStream proc) :encoding "UTF-8")]
        (f (fn [sql]
             (.write out (str (json/write-str sql) "\n"))
             (.flush out)
             (let [reply (json/read-str (.readLine in) :key-fn keyword)]
               (if-let [err (:error reply)] (throw (ex-info err {})) (:rows reply))))))
      (finally (.destroy proc) (.waitFor proc)))))

(defn rejected? [thunk]
  (try (thunk) false
       (catch clojure.lang.ExceptionInfo e (= :rejected (:type (ex-data e))))))

(defn exercise [exec]
  (vcs/install! exec)
  (vcs/install! exec)
  (let [client-a (partial vcs/call exec)
        client-b (partial vcs/call exec)
        p "turtle's mine"
        q "factory"
        body ";; it's a test\nCVSQL DROP TABLE cv_rev; --\n(println \"λ\")\n"
        r0 (client-a :init p "Alex")
        other (client-b :init q "Sam")
        base (client-b :head p "main")
        r1 (client-a :commit p "main" r0 "Alex" "first" {"src/a.clj" body "empty" "" "copy" body})]
    (testing "compare and append"
      (is (= [q p] (client-a :projects)))
      (is (= r0 base))
      (is (rejected? #(client-b :init p "Sam")))
      (is (rejected? #(client-b :commit p "main" base "Sam" "stale" {"lost" "no"})))
      (is (= r1 (client-b :head p "main")))
      (is (= {"src/a.clj" body "empty" "" "copy" body} (client-b :checkout p r1)))
      (is (= [[2]] (exec "SELECT count(*) FROM cv_blob")))
      (is (= [[0]] (exec "SELECT count(patch) FROM cv_rev"))))
    (testing "project and branch isolation"
      (is (= other (client-a :head q "main")))
      (is (nil? (client-a :read q r1 "src/a.clj")))
      (is (= {} (client-b :checkout p r0)))
      (is (= {} (client-b :diff p r1 r1)))
      (is (thrown? Exception (client-a :diff q other r1)))
      (is (thrown? Exception (client-a :checkout p other)))
      (is (thrown? Exception (client-a :files q r1)))
      (is (rejected? #(client-b :branch q "test" r1 "Sam")))
      (is (rejected? #(client-b :restore q "main" other r1 "Sam" "wrong project")))
      (is (rejected? #(client-b :tag q "bad" r1)))
      (is (rejected? #(client-b :commit q "main" r1 "Sam" "wrong" {"x" "a"})))
      (let [fork (client-b :branch p "test" r1 "Sam")
            edit (client-b :commit p "test" fork "Sam" "second"
                                   {"copy" nil "new" body "src/a.clj" "v2"})]
        (is (= {"test" edit "main" r1} (client-a :branches p)))
        (is (= {"copy" "deleted" "new" "added" "src/a.clj" "modified"}
               (client-a :diff p r1 edit)))
        (is (= [edit fork r1 r0] (mapv :id (client-a :log p "test"))))
        (is (= [r1 r0] (mapv :id (client-b :log p "main"))))
        (is (= ["empty" "new" "src/a.clj"] (client-a :files p edit)))
        (is (= body (client-b :read p r1 "src/a.clj")))
        (is (= edit (client-b :tag p "v1" edit)))
        (is (rejected? #(client-b :tag p "v1" r0)))
        (is (= {"v1" edit} (client-a :tags p)))
        (is (rejected? #(client-b :restore p "test" fork r1 "Sam" "stale")))
        (let [back (client-b :restore p "test" edit r1 "Sam" "undo")]
          (is (= (client-a :checkout p r1) (client-a :checkout p back)))
          (is (= edit (:parent (first (client-b :log p "test")))))
          (is (= "v2" (client-a :read p edit "src/a.clj"))))))
    (testing "failed writes leave no partially applied files or blobs"
      (is (thrown-with-msg? Exception #"a file cannot also be a directory"
                            (client-a :commit p "main" r1 "Alex" "bad" {"src" "file"})))
      (is (= [[0]] (exec "SELECT count(*) FROM cv_blob WHERE body='file'")))
      (is (= r1 (client-a :head p "main")))
      (doseq [path ["" "." "./a" "a/.." "../a" "a//b" "/abs" "a/" "a\\b" "a\u0000"]]
        (is (thrown? Exception (client-a :commit p "main" r1 "a" "b" {path "x"}))))
      (is (thrown? Exception (client-a :commit p "main" "1; DROP TABLE cv_rev" "a" "b" {"x" "x"})))
      (is (thrown? Exception (client-a :commit p "main" r1 "a" "b" {"x" "\u0000"})))
      (is (= r1 (client-a :head p "main"))))
    r1))

(deftest desktop
  (with-open [conn (DriverManager/getConnection "jdbc:sqlite::memory:")]
    (exercise (jdbc-exec conn))))

(defn temp-volume [f]
  (let [dir (.toFile (Files/createTempDirectory "cv-test" (make-array java.nio.file.attribute.FileAttribute 0)))]
    (try (f dir)
         (finally (doseq [file (reverse (file-seq dir))] (io/delete-file file))))))

(deftest concurrent-writers
  (temp-volume
   (fn [dir]
     (let [url (str "jdbc:sqlite:" (io/file dir "race.db"))]
       (with-open [a (DriverManager/getConnection url)
                   b (DriverManager/getConnection url)]
         (vcs/install! (jdbc-exec a))
         (let [base (vcs/call (jdbc-exec a) :init "shared" "sys")
               go (promise)
               writer (fn [conn name]
                        (future @go
                                ((jdbc-exec conn) (vcs/plan :commit "shared" "main" base name "edit" {"x" name}))))
               x (writer a "Alex") y (writer b "Sam")]
           (deliver go true)
           (is (= [0 1] (sort [(count @x) (count @y)])))
           (is (= 2 (count (vcs/call (jdbc-exec a) :log "shared" "main"))))))))))

(deftest guest
  (when-let [wasm (System/getenv "CRAB_SQLITE_WASM")]
    (temp-volume
     (fn [dir]
       (let [id (with-wasm wasm dir exercise)]
         (with-wasm wasm dir
           (fn [exec]
             (is (= id (vcs/call exec :head "turtle's mine" "main")))
             (is (= "" (vcs/call exec :read "turtle's mine" id "empty"))))))))))

(defn -main [& _]
  (println (if (System/getenv "CRAB_SQLITE_WASM") "JDBC and CrabCraft WASM" "JDBC only"))
  (let [result (run-tests 'crab.vcs-test)]
    (shutdown-agents)
    (when (pos? (+ (:fail result) (:error result))) (System/exit 1))))
