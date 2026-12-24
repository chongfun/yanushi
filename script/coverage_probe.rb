# Temporary: prints uncovered lines and branches per file to the CI log.
require "json"
rs = JSON.parse(File.read("coverage/.resultset.json"))
cov = rs.values.max_by { |v| v["coverage"].size }["coverage"]
root = Dir.pwd + "/"
tl = cl = tb = cb = 0
cov.sort.each do |path, d|
  rel = path.delete_prefix(root)
  next if rel =~ %r{\A/?(spec|db|vendor)/}
  lines = d["lines"]
  miss = lines.each_with_index.filter_map { |c, i| i + 1 if c == 0 }
  tl += lines.compact.size; cl += lines.compact.count(&:positive?)
  mb = []; n = 0
  (d["branches"] || {}).each do |cond, arms|
    ck = cond.scan(/[a-z_\d]+/)
    arms.each do |arm, count|
      n += 1
      ak = arm.scan(/[a-z_\d&.\"]+/)
      count.to_i.zero? ? mb << "#{ck[0]}@#{ck[2]}:#{ak[0]}@#{ak[2]}" : cb += 1
    end
  end
  tb += n
  next if miss.empty? && mb.empty?
  puts "COV|#{rel}|L #{miss.size}/#{lines.compact.size}|B #{mb.size}/#{n}|#{miss.join(',')}|#{mb.join(' ')}"
end
puts "COVTOTAL|lines #{cl}/#{tl}|branches #{cb}/#{tb}"
