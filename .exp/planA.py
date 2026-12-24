for mut in ("none", "layout", "seal", "noclaim"):
    run_many("mut-" + mut, W + F if mut == "none" else W if mut == "layout" else F, {"MUT": mut}, 1, 1)
