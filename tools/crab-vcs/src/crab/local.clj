(ns crab.local
  "Desktop adapter for a caller-owned SQLite JDBC connection.")

(defn jdbc-exec [conn]
  (fn [sql]
    (with-open [stmt (.createStatement conn)]
      (if (.execute stmt sql)
        (with-open [rs (.getResultSet stmt)]
          (let [cols (range 1 (inc (.getColumnCount (.getMetaData rs))))]
            (loop [rows []]
              (if (.next rs)
                (recur (conj rows (mapv #(.getObject rs (int %)) cols)))
                rows))))
        []))))
