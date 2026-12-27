# Prints the test files of one part, one in each line. Each file is in exactly one part.
#
#   elixir scripts/test_parts.exs PART PARTS
#
# Mix can also divide the files, but only by their names, and then one part takes much longer.
# Here, the longest file comes first, and it goes to the part with the least time. The times are
# in test_times.txt. A new file needs no line there: it counts as 3 seconds.
[part, parts] = Enum.map(System.argv(), &String.to_integer/1)
true = part in 1..parts

times =
  for line <- File.stream!(Path.join(__DIR__, "test_times.txt")),
      [seconds, file] <- [String.split(line)],
      seconds != "#",
      into: %{},
      do: {file, String.to_integer(seconds)}

files =
  Path.wildcard("test/**/*_test.exs")
  |> Enum.map(&{Map.get(times, &1, 3), &1})
  |> Enum.sort_by(fn {seconds, file} -> {-seconds, file} end)

empty = Map.new(1..parts, &{&1, {0, []}})

divided =
  Enum.reduce(files, empty, fn {seconds, file}, all ->
    {shortest, {total, list}} = Enum.min_by(all, fn {number, {total, _}} -> {total, number} end)
    Map.put(all, shortest, {total + seconds, [file | list]})
  end)

{_, list} = divided[part]
if list == [], do: raise("part #{part} of #{parts} has no test file")
list |> Enum.sort() |> Enum.each(&IO.puts/1)
