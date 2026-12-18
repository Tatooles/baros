// The four recorded sets in the History screenshot. Extra rows have no previous set.
export const lastWorkout = Array.from({ length: 4 }, () => ({ weight: "205", reps: "5" }));

/**
 * Match ActiveWorkoutSetSuggestions. The two fields carry forward independently,
 * and only entered values (including drafts) can seed another set.
 * @param {Array<{weight: string, reps: string}>} rows
 */
export function resolveSets(rows) {
  let weight = "";
  let reps = "";
  return rows.map((row, index) => {
    const previous = lastWorkout[index];
    const suggestions = { weight, reps };
    const pounds = Number(row.weight);
    const count = Number(row.reps);
    const validWeight = row.weight !== "" && pounds >= 0 && pounds <= 10_000;
    const validReps = Number.isInteger(count) && count >= 1 && count <= 1_000;
    if (validWeight) weight = String(pounds);
    if (validReps) reps = String(count);

    // A rejected entry stays empty. Only a deliberately blank field takes a fallback.
    const completed = {
      weight: row.weight && !validWeight ? "" : weight || previous?.weight || "",
      reps: row.reps && !validReps ? "" : reps || previous?.reps || "",
    };
    return { suggestions, completed };
  });
}
