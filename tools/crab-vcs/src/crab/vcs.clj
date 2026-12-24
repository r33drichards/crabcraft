(ns crab.vcs
  (:require [clojure.string :as s]))

;; One statement per SQLite exec, including the entire compare-and-append.
;; Branch tips are derived from the append-only revision index. A branch
;; starts with a copy commit whose parent is the selected fork point.
(def schema
  ["CREATE TABLE IF NOT EXISTS cv_rev(
      id INTEGER PRIMARY KEY, project TEXT NOT NULL, branch TEXT NOT NULL,
      parent INTEGER, base INTEGER, author TEXT NOT NULL, message TEXT NOT NULL,
      patch TEXT)"
   "CREATE INDEX IF NOT EXISTS cv_tip ON cv_rev(project,branch,id)"
   "CREATE TABLE IF NOT EXISTS cv_blob(
      id INTEGER PRIMARY KEY, body TEXT NOT NULL UNIQUE)"
   "CREATE TABLE IF NOT EXISTS cv_file(
      rev INTEGER NOT NULL, path TEXT NOT NULL, blob INTEGER NOT NULL,
      PRIMARY KEY(rev,path)) WITHOUT ROWID"
   "CREATE TABLE IF NOT EXISTS cv_tag(
      project TEXT NOT NULL, name TEXT NOT NULL, rev INTEGER NOT NULL,
      PRIMARY KEY(project,name)) WITHOUT ROWID"
   ;; 'base' supplies the tree, 'parent' supplies history. They differ on restore.
   ;; Under BINARY collation, [path+'/', path+'0') contains exactly the descendants.
   ;; JSON null is a deletion. Keep only blob references after applying the patch.
   "CREATE TRIGGER IF NOT EXISTS cv_snapshot AFTER INSERT ON cv_rev BEGIN
      INSERT INTO cv_blob(body)
        SELECT value FROM json_each(NEW.patch) WHERE type='text'
        ON CONFLICT(body) DO NOTHING;
      INSERT INTO cv_file(rev,path,blob)
        SELECT NEW.id,f.path,f.blob FROM cv_file f WHERE f.rev=NEW.base
        AND f.path NOT IN (SELECT key FROM json_each(NEW.patch))
        UNION ALL
        SELECT NEW.id,j.key,b.id FROM json_each(NEW.patch) j
        JOIN cv_blob b ON b.body=j.value;
      SELECT RAISE(ABORT,'a file cannot also be a directory')
        WHERE EXISTS (SELECT 1 FROM cv_file f JOIN cv_file g ON g.rev=f.rev
          WHERE f.rev=NEW.id AND g.path >= f.path||'/' AND g.path < f.path||'0');
      UPDATE cv_rev SET patch=NULL WHERE id=NEW.id;
    END"])

(defn install! [exec]
  (doseq [statement schema] (exec statement))
  :installed)

(defn- check [ok reason]
  (when-not ok (throw (ex-info reason {}))))

;; The guest has no bind-parameter API. Only literals enter generated SQL.
(defn- lit [x]
  (check (and (string? x) (not (s/includes? x "\u0000"))) "Expected NUL-free text")
  (str "'" (s/replace x "'" "''") "'"))

(defn- label [x]
  (check (and (string? x) (not (s/blank? x))) "Expected a nonblank name or message")
  (lit x))

(defn- path-lit [p]
  (check (and (string? p)
              (not (s/includes? p "\\"))
              (not-any? #(s/includes? (str "/" p "/") %) ["//" "/./" "/../"]))
         "Expected a relative file path with no empty, . or .. components")
  (lit p))

(defn- rev [n]
  (check (and (integer? n) (<= 1 n 9007199254740991)) "Expected a positive revision number")
  (str n))

(defn- patch [changes]
  (check (and (map? changes) (seq changes)) "Supply a nonempty map of paths to text or nil")
  (str "(SELECT json_group_object(column1,column2) FROM (VALUES "
       (s/join "," (map (fn [[path body]]
                          (str "(" (path-lit path) "," (if (nil? body) "NULL" (lit body)) ")"))
                        changes))
       "))"))

(defn- tip [project branch]
  (str "(SELECT max(id) FROM cv_rev WHERE project=" (label project)
       " AND branch=" (label branch) ")"))

(defn- belongs [project id]
  (str "EXISTS (SELECT 1 FROM cv_rev WHERE project=" (label project) " AND id=" (rev id) ")"))

(defn- append-sql [project branch parent base author message changes condition]
  (str "INSERT INTO cv_rev(project,branch,parent,base,author,message,patch) SELECT "
       (label project) "," (label branch) "," (if parent (rev parent) "NULL") ","
       (if base (rev base) "NULL") "," (label author) "," (label message) "," changes
       " WHERE " condition
       " AND EXISTS (SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='cv_snapshot')"
       " RETURNING id"))

;; The impossible empty path distinguishes an unknown revision from a valid
;; empty tree or an empty diff, without another trip across Rednet.
(defn- validated-paths [query valid]
  (str "WITH result AS (" query "), valid AS (SELECT " valid " AS ok)
        SELECT * FROM result WHERE (SELECT ok FROM valid)
        UNION ALL SELECT '', 'missing revision' WHERE NOT (SELECT ok FROM valid)
        ORDER BY 1"))

(defn- diff-sql [project a b]
  (validated-paths
   (str "WITH old AS (SELECT path,blob FROM cv_file WHERE rev=" (rev a) "),
             new AS (SELECT path,blob FROM cv_file WHERE rev=" (rev b) "),
             paths AS (SELECT path FROM old UNION SELECT path FROM new)
        SELECT path,CASE WHEN old.blob IS NULL THEN 'added'
                         WHEN new.blob IS NULL THEN 'deleted' ELSE 'modified' END
        FROM paths LEFT JOIN old USING(path) LEFT JOIN new USING(path)
        WHERE old.blob IS NOT new.blob")
   (str (belongs project a) " AND " (belongs project b))))

(defn- history [project branch]
  (str "WITH RECURSIVE chain(id) AS (
          SELECT " (tip project branch) "
          UNION ALL SELECT parent FROM cv_rev JOIN chain USING(id) WHERE parent IS NOT NULL)
        SELECT id,author,message,coalesce(parent,0) FROM cv_rev JOIN chain USING(id)
        ORDER BY id DESC"))

(defn- files-sql [op project id path]
  (let [query (str "SELECT path,body FROM cv_file f JOIN cv_blob b ON f.blob=b.id"
                   " WHERE rev=" (rev id))
        valid (belongs project id)]
    (case op
      :read (str "SELECT body FROM (" query ") WHERE path=" (path-lit path) " AND " valid)
      :files (validated-paths (str "SELECT path,'' FROM cv_file WHERE rev=" (rev id)) valid)
      :checkout (validated-paths query valid))))

(def arities
  {:projects 0 :init 2 :branches 1 :head 2 :branch 4 :commit 6 :restore 6
   :log 2 :tag 3 :tags 1 :read 3 :files 2 :checkout 2 :diff 3})

(defn plan
  "Build one SQL statement for a call. Also used by the ComputerCraft driver."
  [op & args]
  (check (= (get arities op) (count args)) (str "Unknown operation or wrong argument count: " op))
  (let [[project name-or-id third fourth] args]
    (case op
      :projects "SELECT DISTINCT project FROM cv_rev ORDER BY project"
      :init (append-sql project "main" nil nil name-or-id "Initialize" "NULL"
                        (str (tip project "main") " IS NULL"))
      :branches (str "SELECT branch,max(id) FROM cv_rev WHERE project=" (label project)
                     " GROUP BY branch ORDER BY branch")
      :head (str "SELECT id FROM cv_rev WHERE id=" (tip project name-or-id))
      :branch (append-sql project name-or-id third third fourth (str "Branch from " (rev third))
                          "NULL" (str (tip project name-or-id) " IS NULL AND " (belongs project third)))
      :commit (let [[p branch expected author message changes] args]
                (append-sql p branch expected expected author message (patch changes)
                            (str (tip p branch) "=" (rev expected))))
      :restore (let [[p branch expected source author message] args]
                 (append-sql p branch expected source author message "NULL"
                             (str (tip p branch) "=" (rev expected) " AND " (belongs p source))))
      :log (history project name-or-id)
      :tag (str "INSERT INTO cv_tag(project,name,rev) SELECT " (label project) ","
                (label name-or-id) "," (rev third) " WHERE " (belongs project third)
                " ON CONFLICT(project,name) DO NOTHING RETURNING rev")
      :tags (str "SELECT name,rev FROM cv_tag WHERE project=" (label project) " ORDER BY name")
      (:files :read :checkout) (files-sql op project name-or-id third)
      :diff (diff-sql project name-or-id third))))

(defn call
  "exec takes SQL and returns decoded SQLite rows, throwing on transport or SQL errors.
   Successful writes return the revision. Rejected writes throw with :type :rejected."
  [exec op & args]
  (let [rows (exec (apply plan op args))]
    (check (sequential? rows) "Expected decoded rows from sqlite.exec")
    (when (and (#{:checkout :files :diff} op) (= "" (ffirst rows)))
      (throw (ex-info "Revision does not belong to this project" {:type :missing-revision})))
    (case op
      (:init :branch :commit :restore :tag)
      (or (ffirst rows)
          (throw (ex-info "Write rejected. Check the branch head, source revision or name."
                          {:type :rejected :operation op :project (first args)})))
      (:head :read) (ffirst rows)
      (:projects :files) (mapv first rows)
      (:branches :tags :diff :checkout) (into {} rows)
      :log (mapv (fn [[id author message parent]]
                   {:id id :author author :message message :parent (when (pos? parent) parent)})
                 rows))))
